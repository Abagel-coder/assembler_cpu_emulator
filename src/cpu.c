#include "cpu.h"
#include "isa.h"
#include "device.h"

#include <stdio.h>
#include <string.h>

int cpu_silent = 0;

int cpu_capture = 0;
static char cap_buf[8192];
static size_t cap_len = 0;

void cpu_capture_reset(void) { cap_len = 0; cap_buf[0] = '\0'; }
const char *cpu_capture_buf(void) { return cap_buf; }

void cpu_emit(const char *s) {
    if (!cpu_capture) { fputs(s, stdout); return; }
    size_t n = strlen(s);
    if (cap_len + n >= sizeof cap_buf) cpu_capture_reset();   /* overflow: start over */
    memcpy(cap_buf + cap_len, s, n);
    cap_len += n;
    cap_buf[cap_len] = '\0';
}

void cpu_init(CPU *cpu, Memory *mem) {
    for (int i = 0; i < NUM_REGS; i++) {
        cpu->regs[i] = 0;
    }
    cpu->pc = 0;
    cpu->sp = MEM_SIZE;
    cpu->flags.z = cpu->flags.c = cpu->flags.o = cpu->flags.n = 0;
    cpu->mem = mem;
    cpu->halted = 0;
    cpu->icount = 0;
}

static void set_zn(CPU *cpu, uint32_t result) {
    cpu->flags.z = (result == 0);
    cpu->flags.n = (result >> 31) & 1;
}

static void exec_add(CPU *cpu, Instruction ins) {
    uint32_t a = cpu->regs[ins.rdest];
    uint32_t b = cpu->regs[ins.rsrc];
    uint64_t wide = (uint64_t)a + (uint64_t)b;
    uint32_t r = (uint32_t)wide;
    cpu->regs[ins.rdest] = r;
    cpu->flags.c = (wide >> 32) & 1;
    cpu->flags.o = (~(a ^ b) & (a ^ r)) >> 31;
    set_zn(cpu, r);
}

static void exec_sub(CPU *cpu, Instruction ins) {
    uint32_t a = cpu->regs[ins.rdest];
    uint32_t b = cpu->regs[ins.rsrc];
    uint32_t r = a - b;
    cpu->regs[ins.rdest] = r;
    cpu->flags.c = (a < b);
    cpu->flags.o = ((a ^ b) & (a ^ r)) >> 31;
    set_zn(cpu, r);
}

/* Word accesses must be 4-byte aligned and inside memory; anything else halts. */
static int word_ok(uint32_t addr) {
    return (addr & 3) == 0 && addr <= MEM_SIZE - 4;
}

static void bad_access(CPU *cpu, uint32_t addr) {
    fprintf(stderr, "bad memory access 0x%x at PC=0x%x\n", addr, cpu->pc - 4);
    cpu->halted = 1;
}

void cpu_step(CPU *cpu) {
    if (!word_ok(cpu->pc)) {
        fprintf(stderr, "bad fetch address 0x%x\n", cpu->pc);
        cpu->halted = 1;
        return;
    }
    uint32_t raw = mem_read32(cpu->mem, cpu->pc);
    Instruction ins = {
        .opcode = DECODE_OPCODE(raw),
        .rdest  = DECODE_RDEST(raw),
        .rsrc   = DECODE_RSRC(raw),
        .imm    = DECODE_IMM(raw)
    };
    cpu->pc += 4;
    cpu->icount++;

    switch (ins.opcode) {
        case OP_NOP:
            break;
        case OP_HALT:
            cpu->halted = 1;
            break;

        case OP_ADD:
            exec_add(cpu, ins);
            break;
        case OP_SUB:
            exec_sub(cpu, ins);
            break;
        case OP_MUL: {
            uint32_t r = cpu->regs[ins.rdest] * cpu->regs[ins.rsrc];
            cpu->regs[ins.rdest] = r;
            set_zn(cpu, r);
            break;
        }
        case OP_DIV: {
            uint32_t divisor = cpu->regs[ins.rsrc];
            if (divisor == 0) {
                fprintf(stderr, "division by zero at PC=0x%x\n", cpu->pc - 4);
                cpu->halted = 1;
                break;
            }
            uint32_t r = cpu->regs[ins.rdest] / divisor;
            cpu->regs[ins.rdest] = r;
            set_zn(cpu, r);
            break;
        }
        case OP_AND: {
            uint32_t r = cpu->regs[ins.rdest] & cpu->regs[ins.rsrc];
            cpu->regs[ins.rdest] = r;
            set_zn(cpu, r);
            break;
        }
        case OP_OR: {
            uint32_t r = cpu->regs[ins.rdest] | cpu->regs[ins.rsrc];
            cpu->regs[ins.rdest] = r;
            set_zn(cpu, r);
            break;
        }
        case OP_XOR: {
            uint32_t r = cpu->regs[ins.rdest] ^ cpu->regs[ins.rsrc];
            cpu->regs[ins.rdest] = r;
            set_zn(cpu, r);
            break;
        }
        case OP_NOT: {
            uint32_t r = ~cpu->regs[ins.rdest];
            cpu->regs[ins.rdest] = r;
            set_zn(cpu, r);
            break;
        }
        case OP_SHL: {
            uint32_t r = cpu->regs[ins.rdest] << (cpu->regs[ins.rsrc] & 31);
            cpu->regs[ins.rdest] = r;
            set_zn(cpu, r);
            break;
        }
        case OP_SHR: {
            uint32_t r = cpu->regs[ins.rdest] >> (cpu->regs[ins.rsrc] & 31);
            cpu->regs[ins.rdest] = r;
            set_zn(cpu, r);
            break;
        }

        case OP_MAC4: {
            uint32_t a = cpu->regs[ins.rsrc], b = cpu->regs[DECODE_RT(raw)], sum = 0;
            for (int i = 0; i < 32; i += 8)
                sum += (uint32_t)((int8_t)(a >> i) * (int8_t)(b >> i));
            cpu->regs[ins.rdest] += sum;      /* flags are left alone */
            break;
        }

        case OP_MOV:
            cpu->regs[ins.rdest] = cpu->regs[ins.rsrc];
            break;
        case OP_LOAD: {
            uint32_t addr = cpu->regs[ins.rsrc] + (uint32_t)ins.imm;
            if (!word_ok(addr)) { bad_access(cpu, addr); break; }
            cpu->regs[ins.rdest] = mmio_is_device(addr)
                ? mmio_load(addr) : mem_read32(cpu->mem, addr);
            break;
        }
        case OP_STORE: {
            uint32_t addr = cpu->regs[ins.rdest] + (uint32_t)ins.imm;
            uint32_t val = cpu->regs[ins.rsrc];
            if (!word_ok(addr)) { bad_access(cpu, addr); break; }
            if (mmio_is_device(addr)) mmio_store(cpu, addr, val);
            else mem_write32(cpu->mem, addr, val);
            break;
        }
        case OP_LOADI:
            cpu->regs[ins.rdest] = (uint32_t)ins.imm;
            break;
        case OP_PUSH: {
            uint32_t addr = cpu->sp - 4;
            if (!word_ok(addr)) { bad_access(cpu, addr); break; }
            mem_write32(cpu->mem, addr, cpu->regs[ins.rdest]);
            cpu->sp = addr;
            break;
        }
        case OP_POP:
            if (!word_ok(cpu->sp)) { bad_access(cpu, cpu->sp); break; }
            cpu->regs[ins.rdest] = mem_read32(cpu->mem, cpu->sp);
            cpu->sp += 4;
            break;

        case OP_JMP:
            cpu->pc = (uint32_t)ins.imm;
            break;
        case OP_JZ:
            if (cpu->flags.z) cpu->pc = (uint32_t)ins.imm;
            break;
        case OP_JNZ:
            if (!cpu->flags.z) cpu->pc = (uint32_t)ins.imm;
            break;
        case OP_JG:
            if (!cpu->flags.z && cpu->flags.n == cpu->flags.o)
                cpu->pc = (uint32_t)ins.imm;
            break;
        case OP_JL:
            if (cpu->flags.n != cpu->flags.o)
                cpu->pc = (uint32_t)ins.imm;
            break;
        case OP_CALL: {
            uint32_t addr = cpu->sp - 4;
            if (!word_ok(addr)) { bad_access(cpu, addr); break; }
            mem_write32(cpu->mem, addr, cpu->pc);
            cpu->sp = addr;
            cpu->pc = (uint32_t)ins.imm;
            break;
        }
        case OP_RET:
            if (!word_ok(cpu->sp)) { bad_access(cpu, cpu->sp); break; }
            cpu->pc = mem_read32(cpu->mem, cpu->sp);
            cpu->sp += 4;
            break;

        case OP_IN: {
            unsigned long v = 0;
            if (!cpu_silent && scanf("%lu", &v) != 1) v = 0;
            cpu->regs[ins.rdest] = (uint32_t)v;
            break;
        }
        case OP_OUT:
            if (!cpu_silent) {
                char b[16];
                snprintf(b, sizeof b, "%u\n", cpu->regs[ins.rdest]);
                cpu_emit(b);
            }
            break;

        default:
            fprintf(stderr, "Illegal/unimplemented opcode 0x%x at PC=0x%x\n",
                    ins.opcode, cpu->pc - 4);
            cpu->halted = 1;
    }
}

static void trace_line(const CPU *cpu) {
    if (!word_ok(cpu->pc)) return;
    uint32_t raw = mem_read32(cpu->mem, cpu->pc);
    Opcode op = DECODE_OPCODE(raw);
    fprintf(stderr, "PC=%04x  %-5s rd=%u rs=%u imm=%-6d | ",
            cpu->pc, opcode_name(op), DECODE_RDEST(raw), DECODE_RSRC(raw),
            DECODE_IMM(raw));
    for (int i = 0; i < NUM_REGS; i++) {
        fprintf(stderr, "R%d=%u ", i, cpu->regs[i]);
    }
    fprintf(stderr, "SP=%u Z%d C%d O%d N%d\n",
            cpu->sp, cpu->flags.z, cpu->flags.c, cpu->flags.o, cpu->flags.n);
}

void cpu_run(CPU *cpu, int trace) {
    while (!cpu->halted) {
        if (trace) trace_line(cpu);
        cpu_step(cpu);
    }
}
