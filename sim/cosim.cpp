// Runs cpu.c and a Verilated core (the single-cycle core or the pipeline, as
// built) in lockstep. Each time the core retires an instruction, emu executes
// one and the two are compared: registers, PC, SP, flags, memory and console
// output. The first difference stops the run.
//   cosim program.bin [input.txt] [--max N] [--wait SEED] [--predictor P [--ghist-bits N]]
//         [--l1i S:A:B] [--l1d S:A:B] [--repl lru|fifo]
// Both models read console input from input.txt; without it every read gives 0.
// --wait makes each console access wait 0-3 cycles (chosen from SEED) before
// the device accepts it. For cpu_pipe, --predictor names the build's predictor
// as pipe does: at each branch, JMP, CALL and RET that retires, the history,
// table entries and BTB result the core predicted it from must equal those of
// pipe's predictor code (bpred.c), which is then updated with the outcome as
// pipe updates it. --l1i and --l1d give a cpu_pipe build's caches as pipe takes
// them: each instruction that retires must hit or miss in the I-cache, and each
// LOAD, STORE, PUSH, POP, CALL and RET in the D-cache, as pipe's cache code
// (cache.c) says. The summary gives the instruction count, the core's cycles
// from reset to the halt, and how the program ended. The exit status is 0 only
// if the program halted with no difference; stopping at --max (default 10000000
// instructions) gives 1.
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <string>

#include "Vcore.h"
#include "verilated.h"

extern "C" {
#include "bpred.h"
#include "cache.h"
#include "cpu.h"
#include "isa.h"
#include "memory.h"
}

static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__,
              "RAM words are compared with emu's little-endian bytes");

namespace {

constexpr uint32_t RAM_WORDS = MEM_SIZE / 4;
uint32_t ram[RAM_WORDS];        // what the core reads and writes
uint32_t retired[RAM_WORDS];    // RAM as the retired instructions left it

// Memory timing as in sim/tb.v. The caller applies RAM writes after tick().
#ifdef CPU_PIPE
// cpu_pipe: reads return the word addressed before the clock edge. The data
// port's output does not change at an edge where it writes, as in rtl/soc.v.
void settle(Vcore &t) { t.eval(); }

void tick(Vcore &t) {
    const uint32_t ia = t.imem_addr, da = t.dmem_addr;
    const bool we = t.dmem_we;
    t.clk = 1;
    t.eval();
    t.imem_rdata = ram[ia];
    if (!we) t.dmem_rdata = ram[da];
    t.clk = 0;
    t.eval();
}
#else
// cpu_single: reads complete in the same cycle, the fetch first, then the data
// access whose address may depend on the fetched instruction.
void settle(Vcore &t) {
    t.eval();
    t.imem_rdata = ram[t.imem_addr];
    t.eval();
    t.dmem_rdata = ram[t.dmem_addr];
    t.eval();
}

void tick(Vcore &t) {
    t.clk = 1;
    t.eval();
    t.clk = 0;
    t.eval();
}
#endif

bool word_ok(uint32_t addr) { return (addr & 3) == 0 && addr <= MEM_SIZE - 4; }

std::string hex(uint32_t v) {
    char b[16];
    snprintf(b, sizeof b, "0x%08x", v);
    return b;
}

void check(std::string &diff, const std::string &what, uint32_t emu, uint32_t rtl) {
    if (emu != rtl) diff += "  " + what + ": emu " + hex(emu) + "  rtl " + hex(rtl) + "\n";
}

void check_mem(std::string &diff, const Memory &mem, const uint32_t *image) {
    if (memcmp(image, mem.bytes, MEM_SIZE) == 0) return;
    for (uint32_t i = 0; i < RAM_WORDS; i++) {
        uint32_t e;
        memcpy(&e, mem.bytes + 4 * i, 4);
        if (e == image[i]) continue;
        char what[16];
        snprintf(what, sizeof what, "mem[0x%04x]", 4 * i);
        check(diff, what, e, image[i]);
        return;
    }
}

std::string flag_text(unsigned z, unsigned c, unsigned o, unsigned n) {
    char b[16];
    snprintf(b, sizeof b, "Z%u C%u O%u N%u", z, c, o, n);
    return b;
}

std::string quoted(const std::string &s) {
    std::string q = "\"";
    for (unsigned char ch : s) {
        char b[8];
        if (ch == '\n') {
            q += "\\n";
        } else if (ch >= 0x20 && ch < 0x7f && ch != '"' && ch != '\\') {
            q += static_cast<char>(ch);
        } else {
            snprintf(b, sizeof b, "\\x%02x", ch);
            q += b;
        }
    }
    return q + "\"";
}

// As emu prints it: nothing for a NUL character.
void printed(std::string &out, bool dec, bool chr, uint32_t value) {
    if (dec) out += std::to_string(value) + "\n";
    if (chr && (value & 0xff) != 0) out += static_cast<char>(value & 0xff);
}

struct Write {
    uint32_t word, value;
};

std::string write_text(const Write &w) {
    char b[48];
    snprintf(b, sizeof b, "mem[0x%04x] = 0x%08x", 4 * w.word, w.value);
    return b;
}

struct Fetch {
    uint32_t pc, word;
    bool ok;
};

std::string insn_text(const Fetch &f) {
    char text[64] = "(bad fetch address)";
    if (f.ok) isa_disasm(text, sizeof text, f.word);
    char line[96];
    snprintf(line, sizeof line, "0x%04x  %s", f.pc, text);
    return line;
}

#ifdef CPU_PIPE
// cpu_pipe's retire_pred: what fetch predicted the retiring instruction from.
struct Predicted {
    unsigned taken, hit, target, hist, bim, gsh, ch, ch3;
};

Predicted unpack(uint64_t v) {
    return {unsigned(v >> 37 & 1),     unsigned(v >> 36 & 1), unsigned(v >> 22 & 0x3fff),
            unsigned(v >> 12 & 0x3ff), unsigned(v >> 10 & 3), unsigned(v >> 8 & 3),
            unsigned(v >> 6 & 3),      unsigned(v & 0x3f)};
}

// pipe's control_penalty for the instruction at pc that went to next.
void check_prediction(std::string &diff, BPredictor &bp, uint32_t pc, uint32_t word, uint32_t next,
                      const Predicted &p) {
    const Opcode op = DECODE_OPCODE(word);
    const bool cond = op == OP_JZ || op == OP_JNZ || op == OP_JG || op == OP_JL;
    if (!cond && op != OP_JMP && op != OP_CALL && op != OP_RET) return;
    const uint32_t mask = (1u << bp.ghist_bits) - 1, hist = bp.ghist & mask;
    const uint32_t bi = pc >> 2 & bp.mask, gi = ((pc >> 2) ^ hist) & bp.mask;
    auto expect = [&diff](const char *what, unsigned want, unsigned got) {
        if (want != got)
            diff += std::string("  predictor ") + what + ": bpred.c " + std::to_string(want) + "  rtl " +
                    std::to_string(got) + "\n";
    };
    if (cond) {
        expect("taken", bp_predict(&bp, pc), p.taken);
        if (bp.kind == BP_BIMODAL1 || bp.kind == BP_BIMODAL2) expect("bimodal entry", bp.table[bi], p.bim);
        if (bp.kind == BP_GSHARE) expect("gshare entry", bp.table[gi], p.gsh);
        if (bp.kind == BP_GSHARE || bp.kind == BP_TOURNAMENT || bp.kind == BP_TOURNAMENT3)
            expect("history", hist, p.hist & mask);
        if (bp.kind == BP_TOURNAMENT || bp.kind == BP_TOURNAMENT3) {
            expect("bimodal entry", bp.table[bi], p.bim);
            expect("gshare entry", bp.gtable[gi], p.gsh);
        }
        if (bp.kind == BP_TOURNAMENT) expect("chooser entry", bp.chooser[hist & bp.mask], p.ch);
        if (bp.kind == BP_TOURNAMENT3)
            expect("chooser entries",
                   unsigned(bp.chooser[3 * bi] << 4 | bp.chooser[3 * bi + 1] << 2 | bp.chooser[3 * bi + 2]), p.ch3);
    } else {
        expect("taken", 1, p.taken);
    }
    uint32_t target = 0;
    const int hit = btb_lookup(&bp, pc, &target);
    expect("BTB hit", static_cast<unsigned>(hit), p.hit);
    if (hit && p.hit) expect("BTB target", target >> 2 & 0x3fff, p.target);
    const bool taken = next != pc + 4;
    if (cond) bp_update(&bp, pc, taken);
    if (taken) btb_update(&bp, pc, next);
}

// The address of the instruction's data access, as pipe takes it, if it has one.
bool data_address(const CPU &cpu, uint32_t word, uint32_t &a) {
    const uint32_t imm = static_cast<uint32_t>(DECODE_IMM(word));
    switch (DECODE_OPCODE(word)) {
        case OP_LOAD:  a = cpu.regs[DECODE_RSRC(word)] + imm; return true;
        case OP_STORE: a = cpu.regs[DECODE_RDEST(word)] + imm; return true;
        case OP_PUSH:
        case OP_CALL:  a = cpu.sp - 4; return true;
        case OP_POP:
        case OP_RET:   a = cpu.sp; return true;
        default:       return false;
    }
}

void check_miss(std::string &diff, const char *cache, uint32_t addr, bool want, bool got) {
    if (want != got)
        diff += std::string("  ") + cache + " at " + hex(addr) + ": cache.c " + (want ? "miss" : "no miss") +
                "  rtl " + (got ? "miss" : "no miss") + "\n";
}
#endif

const char *ending(bool halted, bool fetch_fault, unsigned cause) {
    static const char *const names[] = {"halt", "divide by zero", "illegal opcode", "bad address"};
    if (!halted) return "step limit";
    return fetch_fault ? "bad fetch address" : names[cause & 3];
}

}  // namespace

int main(int argc, char **argv) {
    const char *pos[2] = {nullptr, nullptr};
    const char *predictor = "none", *l1i = nullptr, *l1d = nullptr, *repl = "lru";
    int npos = 0, ghist_bits = 8;
    uint64_t max_steps = 10000000, wait_seed = 0;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--max") == 0 && i + 1 < argc) max_steps = strtoull(argv[++i], nullptr, 0);
        else if (strcmp(argv[i], "--wait") == 0 && i + 1 < argc) wait_seed = strtoull(argv[++i], nullptr, 0);
        else if (strcmp(argv[i], "--predictor") == 0 && i + 1 < argc) predictor = argv[++i];
        else if (strcmp(argv[i], "--ghist-bits") == 0 && i + 1 < argc) ghist_bits = atoi(argv[++i]);
        else if (strcmp(argv[i], "--l1i") == 0 && i + 1 < argc) l1i = argv[++i];
        else if (strcmp(argv[i], "--l1d") == 0 && i + 1 < argc) l1d = argv[++i];
        else if (strcmp(argv[i], "--repl") == 0 && i + 1 < argc) repl = argv[++i];
        else if (npos < 2) pos[npos++] = argv[i];
        else npos = 3;
    }
    static const char *const kinds[] = {"none", "static", "1bit", "2bit", "gshare", "tournament", "tournament3"};
    int kind = -1;
    for (int k = 0; k < 7; k++)
        if (strcmp(predictor, kinds[k]) == 0) kind = k;
    CacheConfig icfg = {1, 0, 0, 0, strcmp(repl, "fifo") == 0 ? REPL_FIFO : REPL_LRU, 1, 1}, dcfg = icfg;
    const bool bad_cache =
        (l1i && sscanf(l1i, "%d:%d:%d", &icfg.size_bytes, &icfg.assoc, &icfg.block_bytes) != 3) ||
        (l1d && sscanf(l1d, "%d:%d:%d", &dcfg.size_bytes, &dcfg.assoc, &dcfg.block_bytes) != 3) ||
        (strcmp(repl, "lru") != 0 && strcmp(repl, "fifo") != 0);
    if (npos < 1 || npos > 2 || kind < 0 || ghist_bits < 1 || ghist_bits > 10 || bad_cache) {
        fprintf(stderr, "usage: %s program.bin [input.txt] [--max N] [--wait SEED] [--predictor P [--ghist-bits N]]\n"
                        "       [--l1i S:A:B] [--l1d S:A:B] [--repl lru|fifo]\n"
                        "P: none static 1bit 2bit gshare tournament tournament3; N: 1-10\n", argv[0]);
        return 2;
    }
#ifdef CPU_PIPE
    BPredictor bp;
    if (kind != BP_NONE) bp_init(&bp, static_cast<BpKind>(kind), 10, ghist_bits);
    Cache ic, dc;
    if (l1i) cache_init(&ic, icfg);
    if (l1d) cache_init(&dc, dcfg);
#else
    if (kind != 0 || l1i || l1d) {
        fprintf(stderr, "--predictor, --l1i and --l1d need a cpu_pipe build\n");
        return 2;
    }
#endif
    const char *prog = pos[0];
    const char *input = npos == 2 ? pos[1] : "/dev/null";

    static Memory mem;
    mem_init(&mem);
    FILE *f = fopen(prog, "rb");
    if (!f) {
        fprintf(stderr, "cannot open %s\n", prog);
        return 2;
    }
    const size_t n = fread(mem.bytes, 1, MEM_SIZE, f);
    fclose(f);
    if (n == 0) {
        fprintf(stderr, "%s is empty\n", prog);
        return 2;
    }
    memcpy(ram, mem.bytes, MEM_SIZE);
    memcpy(retired, mem.bytes, MEM_SIZE);

    // emu reads console input from stdin; the core gets the same values from a
    // second handle on the file, parsed the same way.
    FILE *rtl_in = fopen(input, "r");
    if (!rtl_in || !freopen(input, "r", stdin)) {
        fprintf(stderr, "cannot open %s\n", input);
        return 2;
    }

    CPU cpu;
    cpu_init(&cpu, &mem);
    cpu_capture = 1;
    cpu_capture_reset();

    VerilatedContext ctx;
    Vcore top{&ctx};
    top.clk = 0;
    top.rst = 1;
    top.con_rdata = 0;
    top.con_ready = 1;
    settle(top);
    for (int i = 0; i < 1024; i++) tick(top);   // cpu_pipe clears its predictor tables
    top.rst = 0;

    Fetch past[8] = {};
    std::deque<Write> writes;   // RAM writes no retired instruction has claimed yet
    std::string output;         // the same for console output
    uint64_t steps = 0, cycles = 0, rng = wait_seed * 0x9E3779B97F4A7C15ull + 1;
    int idle = 0, wait_left = -1;
    bool fetch_fault = false;
    while (!cpu.halted && steps < max_steps) {
        settle(top);
        bool ready = true;
        if (wait_seed && (top.con_dec || top.con_chr || top.con_rd)) {
            if (wait_left < 0) {
                rng ^= rng << 13, rng ^= rng >> 7, rng ^= rng << 17;
                wait_left = static_cast<int>(rng % 4);
            }
            ready = wait_left == 0;
            wait_left = ready ? -1 : wait_left - 1;
        }
        top.con_ready = ready;
        top.eval();
        if (ready && top.con_rd) {
            unsigned long v = 0;
            if (fscanf(rtl_in, "%lu", &v) != 1) v = 0;
            top.con_rdata = static_cast<uint32_t>(v);
            top.eval();
        }
        if (ready) printed(output, top.con_dec, top.con_chr, top.con_wdata);
        const bool we = top.dmem_we;
        const Write w = {top.dmem_addr, top.dmem_wdata};
        tick(top);
        cycles++;
        if (we) {
            ram[w.word] = w.value;
            writes.push_back(w);
        }

        if (!top.retire && !top.halted) {
            if (++idle == 4096) {
                printf("the core stopped retiring at PC 0x%04x\n", top.arch_pc);
                return 1;
            }
            continue;
        }
        idle = 0;

        // The pipeline writes RAM and prints a cycle before the instruction
        // retires. Each write and each character must be claimed, in order, by
        // the retire port's record of what the retiring instruction did.
        std::string diff, rtl_out;
        if (top.retire) {
            if (top.retire_we) {
                const Write r = {top.retire_waddr, top.retire_wdata};
                if (writes.empty() || writes.front().word != r.word || writes.front().value != r.value)
                    diff += "  RAM: the instruction wrote " + write_text(r) + ", the core's next write was " +
                            (writes.empty() ? std::string("none") : write_text(writes.front())) + "\n";
                else
                    writes.pop_front();
                retired[r.word] = r.value;
            }
            printed(rtl_out, top.retire_dec, top.retire_chr, top.retire_wdata);
            if (output.compare(0, rtl_out.size(), rtl_out) != 0)
                diff += "  console: the instruction printed " + quoted(rtl_out) + ", the core printed " +
                        quoted(output) + "\n";
            else
                output.erase(0, rtl_out.size());
        }

        const Fetch cur = {cpu.pc, word_ok(cpu.pc) ? mem_read32(&mem, cpu.pc) : 0, word_ok(cpu.pc)};
#ifdef CPU_PIPE
        uint32_t data_addr = 0;
        const bool has_data = data_address(cpu, cur.word, data_addr);
#endif
        const uint64_t icount = cpu.icount;
        cpu_step(&cpu);
        steps++;
        const bool emu_retired = cpu.icount != icount;
        fetch_fault = !emu_retired;

        if (emu_retired != static_cast<bool>(top.retire)) {
            diff += emu_retired ? "  emu retired the instruction, the core did not\n"
                                : "  the core retired an instruction, emu did not\n";
        } else if (emu_retired) {
            check(diff, "PC", cur.pc, top.retire_pc);
            check(diff, "instruction", cur.word, top.retire_insn);
#ifdef CPU_PIPE
            if (kind != BP_NONE) check_prediction(diff, bp, cur.pc, cur.word, cpu.pc, unpack(top.retire_pred));
            if (l1i) check_miss(diff, "I-cache", cur.pc, !cache_access(&ic, cur.pc), top.retire_miss >> 1 & 1);
            if (l1d)
                check_miss(diff, "D-cache", data_addr, has_data && !cache_access(&dc, data_addr),
                           top.retire_miss & 1);
#endif
        }
        check(diff, "next PC", cpu.pc, top.arch_pc);
        for (int r = 0; r < NUM_REGS; r++) check(diff, "R" + std::to_string(r), cpu.regs[r], top.arch_regs[r]);
        check(diff, "SP", cpu.sp, top.arch_sp);
        const unsigned fl = top.arch_flags;
        const std::string emu_flags = flag_text(cpu.flags.z, cpu.flags.c, cpu.flags.o, cpu.flags.n);
        const std::string rtl_flags = flag_text(fl >> 3 & 1, fl >> 2 & 1, fl >> 1 & 1, fl & 1);
        if (emu_flags != rtl_flags) diff += "  flags: emu " + emu_flags + "  rtl " + rtl_flags + "\n";
        check(diff, "halted", cpu.halted != 0, top.halted);
        check_mem(diff, mem, retired);
        const std::string emu_out = cpu_capture_buf();
        if (emu_out != rtl_out) diff += "  output: emu " + quoted(emu_out) + "  rtl " + quoted(rtl_out) + "\n";
        if (cpu.halted && !writes.empty())
            diff += "  RAM: the core wrote " + write_text(writes.front()) + " for no retired instruction\n";
        if (cpu.halted && !output.empty())
            diff += "  console: the core printed " + quoted(output) + " for no retired instruction\n";

        if (!diff.empty()) {
            printf("mismatch at step %llu: %s\n%s", static_cast<unsigned long long>(steps),
                   insn_text(cur).c_str(), diff.c_str());
            if (steps > 1) printf("previous instructions:\n");
            for (uint64_t k = steps > 8 ? steps - 8 : 1; k < steps; k++)
                printf("  %s\n", insn_text(past[k % 8]).c_str());
            return 1;
        }
        past[steps % 8] = cur;
        cpu_capture_reset();
    }

    printf("%llu instructions, %llu cycles, %s\n", static_cast<unsigned long long>(cpu.icount),
           static_cast<unsigned long long>(cycles), ending(cpu.halted, fetch_fault, top.halt_cause));
    top.final();
    return cpu.halted ? 0 : 1;
}
