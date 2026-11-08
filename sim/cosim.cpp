// Runs cpu.c and the Verilated single-cycle core in lockstep. After every
// instruction it compares registers, PC, SP, flags, memory and console output,
// and stops at the first difference.
//   cosim program.bin [input.txt] [--max N]
// Both models read console input from input.txt; without it every read gives 0.
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

#include "Vcpu_single.h"
#include "verilated.h"

extern "C" {
#include "cpu.h"
#include "isa.h"
#include "memory.h"
}

static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__,
              "RAM words are compared with emu's little-endian bytes");

namespace {

constexpr uint32_t RAM_WORDS = MEM_SIZE / 4;
uint32_t ram[RAM_WORDS];

// Reads complete in the same cycle, as in sim/tb.v: the fetch first, then the
// data access whose address depends on the fetched instruction.
void settle(Vcpu_single &t) {
    t.eval();
    t.imem_rdata = ram[t.imem_addr];
    t.eval();
    t.dmem_rdata = ram[t.dmem_addr];
    t.eval();
}

void tick(Vcpu_single &t) {
    t.clk = 1;
    t.eval();
    t.clk = 0;
    t.eval();
}

bool word_ok(uint32_t addr) { return (addr & 3) == 0 && addr <= MEM_SIZE - 4; }

std::string hex(uint32_t v) {
    char b[16];
    snprintf(b, sizeof b, "0x%08x", v);
    return b;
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

const char *ending(bool halted, unsigned cause) {
    static const char *const names[] = {"halt", "divide by zero", "illegal opcode", "bad address"};
    return halted ? names[cause & 3] : "step limit";
}

}  // namespace

int main(int argc, char **argv) {
    const char *pos[2] = {nullptr, nullptr};
    int npos = 0;
    uint64_t max_steps = 10000000;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--max") == 0 && i + 1 < argc) max_steps = strtoull(argv[++i], nullptr, 0);
        else if (npos < 2) pos[npos++] = argv[i];
        else npos = 3;
    }
    if (npos < 1 || npos > 2) {
        fprintf(stderr, "usage: %s program.bin [input.txt] [--max N]\n", argv[0]);
        return 2;
    }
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
    Vcpu_single top{&ctx};
    top.clk = 0;
    top.rst = 1;
    top.con_rdata = 0;
    settle(top);
    tick(top);
    top.rst = 0;

    Fetch past[8] = {};
    std::string rtl_out;
    uint64_t steps = 0;
    int idle = 0;
    while (!cpu.halted && steps < max_steps) {
        settle(top);
        if (top.con_rd) {
            unsigned long v = 0;
            if (fscanf(rtl_in, "%lu", &v) != 1) v = 0;
            top.con_rdata = static_cast<uint32_t>(v);
            top.eval();
        }
        if (top.con_dec) rtl_out += std::to_string(top.con_wdata) + "\n";
        if (top.con_chr) rtl_out += static_cast<char>(top.con_wdata & 0xff);
        const bool we = top.dmem_we;
        const uint32_t waddr = top.dmem_addr, wdata = top.dmem_wdata;
        tick(top);
        if (we) ram[waddr] = wdata;

        if (!top.retire && !top.halted) {
            if (++idle == 16) {
                printf("the core stopped retiring at PC 0x%04x\n", top.arch_pc);
                return 1;
            }
            continue;
        }
        idle = 0;

        const Fetch cur = {cpu.pc, word_ok(cpu.pc) ? mem_read32(&mem, cpu.pc) : 0, word_ok(cpu.pc)};
        const uint64_t icount = cpu.icount;
        cpu_step(&cpu);
        steps++;

        std::string diff;
        auto check = [&diff](const std::string &what, uint32_t emu, uint32_t rtl) {
            if (emu != rtl) diff += "  " + what + ": emu " + hex(emu) + "  rtl " + hex(rtl) + "\n";
        };
        const bool retired = cpu.icount != icount;
        if (retired != static_cast<bool>(top.retire)) {
            diff += retired ? "  emu retired the instruction, the core did not\n"
                            : "  the core retired an instruction, emu did not\n";
        } else if (retired) {
            check("PC", cur.pc, top.retire_pc);
            check("instruction", cur.word, top.retire_insn);
        }
        check("next PC", cpu.pc, top.arch_pc);
        for (int r = 0; r < NUM_REGS; r++) check("R" + std::to_string(r), cpu.regs[r], top.arch_regs[r]);
        check("SP", cpu.sp, top.arch_sp);
        const unsigned fl = top.arch_flags;
        const std::string emu_flags = flag_text(cpu.flags.z, cpu.flags.c, cpu.flags.o, cpu.flags.n);
        const std::string rtl_flags = flag_text(fl >> 3 & 1, fl >> 2 & 1, fl >> 1 & 1, fl & 1);
        if (emu_flags != rtl_flags) diff += "  flags: emu " + emu_flags + "  rtl " + rtl_flags + "\n";
        check("halted", cpu.halted != 0, top.halted);
        if (memcmp(ram, mem.bytes, MEM_SIZE) != 0) {
            for (uint32_t i = 0; i < RAM_WORDS; i++) {
                const uint32_t e = mem_read32(&mem, 4 * i);
                if (e == ram[i]) continue;
                char what[16];
                snprintf(what, sizeof what, "mem[0x%04x]", 4 * i);
                check(what, e, ram[i]);
                break;
            }
        }
        const std::string emu_out = cpu_capture_buf();
        if (emu_out != rtl_out) diff += "  output: emu " + quoted(emu_out) + "  rtl " + quoted(rtl_out) + "\n";

        if (!diff.empty()) {
            printf("mismatch at step %llu: %s\n%s", static_cast<unsigned long long>(steps),
                   insn_text(cur).c_str(), diff.c_str());
            if (steps > 1) printf("previous instructions:\n");
            for (uint64_t k = steps > 8 ? steps - 8 : 1; k < steps; k++)
                printf("  %s\n", insn_text(past[k % 8]).c_str());
            return 1;
        }
        past[steps % 8] = cur;
        rtl_out.clear();
        cpu_capture_reset();
    }

    printf("%llu instructions, %s\n", static_cast<unsigned long long>(cpu.icount),
           ending(cpu.halted, top.halt_cause));
    top.final();
    return 0;
}
