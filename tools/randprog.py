#!/usr/bin/env python3
"""Write random assembly programs for the lockstep co-simulation.

    python3 tools/randprog.py [--seed S] [--count N] OUTDIR

For each seed from S to S+N-1, writes OUTDIR/rand_<seed>.asm and a .in file of
console input; a seed always gives the same program. Programs use every
instruction, with bounded loops (some only two or three instructions long),
nested calls, stack traffic, console I/O, branches on flags from arithmetic
near the signed limits, and runs of branches back to back. Some jumps, calls and
returns go to the next instruction, an unreachable instruction sits right behind
some RETs, and some instructions are encoded with random bits in their unused
fields. About a third of the programs also contain one fault or device halt.
"""

import argparse
import os
import random

OPCODES = ("NOP HALT ADD SUB MUL DIV AND OR XOR NOT SHL SHR MOV LOAD STORE LOADI "
           "PUSH POP JMP JZ JNZ JG JL CALL RET IN OUT MAC4").split()
OP = {name: code for code, name in enumerate(OPCODES)}

DATA = 0x4000   # loads and stores stay in DATA .. DATA + 0xFFF
MMIO = 0xE000
ALU = ["ADD", "ADD", "SUB", "SUB", "MUL", "AND", "OR", "XOR", "SHL", "SHR", "MOV", "MAC4", "MAC4"]
VALUES = [0, 1, -1, 2, -2, 31, 32, 33, 0x7FFF, 0x8000, 0x7FFFF, -0x80000]
SHIFTS = [0, 1, 31, 32, 33, 63, 64, -1]
FAULTS = ["div0", "illegal", "unaligned", "out_of_range", "bad_jump", "bad_return",
          "empty_stack", "device_halt"]
JUNK = 0.15


class Program:
    def __init__(self, rng):
        self.rng = rng
        self.items = []
        self.nlabels = 0
        self.subs = []

    def label(self):
        self.nlabels += 1
        return "L%d" % self.nlabels

    def place(self, name):
        self.items.append(("label", name))

    def asm(self, text):
        self.items.append(("asm", text))

    def word(self, op, rd, rs, imm, note, target=None):
        self.items.append(("word", op, rd, rs, imm, note, target))

    def reg(self, avoid=()):
        return self.rng.choice([r for r in range(8) if r not in avoid])

    def value(self):
        k = self.rng.random()
        if k < 0.35:
            return self.rng.choice(VALUES)
        if k < 0.7:
            return self.rng.randint(-40, 40)
        return self.rng.randint(-0x80000, 0x7FFFF)

    # Single instructions. With probability JUNK they are written as .word with
    # random bits in the fields the instruction ignores.
    def emit(self, text, op, rd, rs, imm, target=None):
        if self.rng.random() < JUNK:
            self.word(op, rd, rs, imm, text + ", junk in unused fields", target)
        else:
            self.asm(text)

    def junk_bits(self, bits):
        return self.rng.randrange(1 << bits)

    def rr(self, op, rd, rs):
        self.emit("%s R%d, R%d" % (op, rd, rs), op, rd, rs, self.junk_bits(20))

    def mac4(self, rd, rs, rt):
        self.emit("MAC4 R%d, R%d, R%d" % (rd, rs, rt), "MAC4", rd, rs, rt << 17 | self.junk_bits(17))

    def one(self, op, rd):
        self.emit("%s R%d" % (op, rd), op, rd, self.junk_bits(3), self.junk_bits(20))

    def loadi(self, rd, v):
        self.emit("LOADI R%d, %d" % (rd, v), "LOADI", rd, self.junk_bits(3), v)

    def jump(self, op, target):
        self.emit("%s %s" % (op, target), op, self.junk_bits(3), self.junk_bits(3), 0, target)

    def bare(self, op):
        self.emit(op, op, self.junk_bits(3), self.junk_bits(3), self.junk_bits(20))

    # Code that never writes a register in `avoid`, touches the stack or jumps,
    # so it can sit in loop bodies and skipped blocks.
    def simple(self, avoid=()):
        k = self.rng.random()
        if k < 0.42:
            self.alu(avoid)
        elif k < 0.55:
            self.loadi(self.reg(avoid), self.value())
        elif k < 0.62:
            d = self.reg(avoid)
            self.loadi(d, self.value() or 7)
            self.rr("DIV", self.reg(avoid), d)
        elif k < 0.67:
            self.one("NOT", self.reg(avoid))
        elif k < 0.84:
            self.mem(avoid)
        elif k < 0.96:
            self.io(avoid)
        else:
            self.bare("NOP")

    def alu(self, avoid=()):
        op = self.rng.choice(ALU)
        rd = self.reg(avoid)
        if op == "MAC4":
            self.mac4(rd, self.reg(), self.reg())
            return
        if op in ("SHL", "SHR") and self.rng.random() < 0.4:
            rs = self.reg(avoid)
            self.loadi(rs, self.rng.choice(SHIFTS))
        else:
            rs = self.reg()
        self.rr(op, rd, rs)

    def mem(self, avoid=()):
        base = self.reg(avoid)
        off = 4 * self.rng.randint(-8, 8)
        self.loadi(base, DATA + 4 * self.rng.randrange(0x400) - off)
        k = self.rng.random()
        if k < 0.6:
            self.asm("STORE [R%d%+d], R%d" % (base, off, self.reg()))
        if k >= 0.3:
            self.asm("LOAD R%d, [R%d%+d]" % (self.reg(avoid), base, off))

    def io(self, avoid=()):
        k = self.rng.random()
        if k < 0.3:
            self.one("OUT", self.reg())
            return
        if k < 0.45:
            self.one("IN", self.reg(avoid))
            return
        dev = self.reg(avoid)
        self.loadi(dev, MMIO)
        if k < 0.6:
            self.asm("STORE [R%d+0], R%d" % (dev, self.reg()))
        elif k < 0.75:
            ch = self.reg(avoid + (dev,))
            # Low byte 1-255: emu's console prints nothing for a NUL.
            self.loadi(ch, self.rng.randint(-0x800, 0x7FF) * 256 + self.rng.randint(1, 255))
            self.asm("STORE [R%d+4], R%d" % (dev, ch))
        elif k < 0.88:
            self.asm("LOAD R%d, [R%d+8]" % (self.reg(avoid), dev))
        elif k < 0.94:
            self.asm("LOAD R%d, [R%d%+d]" % (self.reg(avoid), dev, self.rng.choice([0, 4, 12])))
        else:
            self.asm("STORE [R%d+8], R%d" % (dev, self.reg()))

    def branch(self):
        self.alu()
        skip = self.label()
        self.jump(self.rng.choice(["JZ", "JNZ", "JG", "JL", "JMP"]), skip)
        for _ in range(self.rng.randint(0, 4)):
            self.simple()
        self.place(skip)

    def branch_run(self, avoid=()):
        # Two to four conditional branches on the same flags, each skipping
        # nothing or one NOP, so that one is fetched right behind another.
        self.alu(avoid)
        for _ in range(self.rng.randint(2, 4)):
            skip = self.label()
            self.jump(self.rng.choice(["JZ", "JNZ", "JG", "JL"]), skip)
            if self.rng.random() < 0.4:
                self.bare("NOP")
            self.place(skip)

    def big(self, rd, tmp):
        # A value at or next to 2**31 - 1 or -2**31 (LOADI only takes 20 bits).
        self.loadi(rd, 1)
        self.loadi(tmp, 31)
        self.rr("SHL", rd, tmp)
        if self.rng.random() < 0.5:
            self.one("NOT", rd)
        if self.rng.random() < 0.5:
            self.loadi(tmp, self.rng.choice([1, -1]))
            self.rr("ADD", rd, tmp)

    def flag_branch(self):
        # ADD or SUB near the signed limits often overflows; up to two later
        # instructions change only Z and N, or no flags, before a branch reads them.
        a, b, t = self.rng.sample(range(8), 3)
        for r in (a, b):
            if self.rng.random() < 0.6:
                self.big(r, t)
            else:
                self.loadi(r, self.rng.choice([0, 1, -1, 2, -2]))
        self.rr(self.rng.choice(["ADD", "SUB"]), a, b)
        for _ in range(self.rng.randint(0, 2)):
            k = self.rng.random()
            if k < 0.6:
                self.rr(self.rng.choice(["MUL", "AND", "OR", "XOR", "SHL", "SHR"]), self.reg(), self.reg())
            elif k < 0.75:
                self.one("NOT", self.reg())
            elif k < 0.85:
                self.loadi(self.reg(), self.value())
            elif k < 0.95:
                self.mac4(self.reg(), self.reg(), self.reg())
            else:
                self.bare("NOP")
        skip = self.label()
        self.jump(self.rng.choice(["JG", "JL", "JZ", "JNZ"]), skip)
        for _ in range(self.rng.randint(1, 3)):
            self.simple()
        self.place(skip)

    def next_hop(self):
        # A CALL, or a RET to a pushed address, that goes to the next instruction.
        nxt = self.label()
        r = self.reg()
        if self.rng.random() < 0.5:
            self.jump("CALL", nxt)
            self.place(nxt)
            self.one("POP", r)
        else:
            self.asm("LOADI R%d, %s" % (r, nxt))
            self.one("PUSH", r)
            self.bare("RET")
            self.place(nxt)

    def unreachable(self):
        # Never runs: it sits right behind a RET, where a pipeline has already
        # fetched it and must drop it.
        k = self.rng.random()
        r, s = self.reg(), self.reg()
        if k < 0.15:
            self.bare("HALT")
        elif k < 0.25:
            op = self.rng.randrange(len(OPCODES), 64)
            self.items.append(("raw", op << 26 | self.rng.randrange(1 << 26), "undefined opcode 0x%02X" % op))
        elif k < 0.45:
            self.one(self.rng.choice(["PUSH", "POP", "OUT", "IN"]), r)
        elif k < 0.6:
            self.asm("STORE [R%d%+d], R%d" % (r, 4 * self.rng.randint(-4, 4), s))
        elif k < 0.7:
            self.asm("LOAD R%d, [R%d%+d]" % (r, s, self.rng.choice([0, 1, 2, 4])))
        elif k < 0.8:
            self.rr("DIV", r, s)
        elif k < 0.9:
            self.jump(self.rng.choice(["JMP", "CALL"]), self.rng.choice(self.subs))
        else:
            self.bare("RET")

    def loop(self):
        count = self.reg()
        one = self.reg((count,))
        top = self.label()
        self.loadi(count, self.rng.randint(1, 6))
        self.place(top)
        for _ in range(self.rng.randint(1, 6)):
            if self.rng.random() < 0.2:
                self.branch_run((count,))
            else:
                self.simple((count,))
        self.loadi(one, 1)
        self.rr("SUB", count, one)
        self.jump(self.rng.choice(["JNZ", "JG"]), top)

    def tight_loop(self):
        # A loop of two or three instructions, sometimes run more than once from
        # an outer loop: each pass fetches the loop branch while the previous
        # pass's is still in EX or MEM.
        count = self.reg()
        one = self.reg((count,))
        outer = self.reg((count, one)) if self.rng.random() < 0.5 else None
        self.loadi(one, 1)
        if outer is not None:
            again = self.label()
            self.loadi(outer, self.rng.randint(2, 3))
            self.place(again)
        top = self.label()
        self.loadi(count, self.rng.randint(1, 12))
        self.place(top)
        if self.rng.random() < 0.4:
            self.rr(self.rng.choice(["ADD", "XOR", "MUL", "MOV"]), self.reg((count, one, outer)), self.reg())
        self.rr("SUB", count, one)
        self.jump(self.rng.choice(["JNZ", "JG"]), top)
        if outer is not None:
            self.rr("SUB", outer, one)
            self.jump("JNZ", again)

    def stack(self):
        regs = [self.reg() for _ in range(self.rng.randint(1, 3))]
        for r in regs:
            self.one("PUSH", r)
        for _ in range(self.rng.randint(0, 2)):
            self.simple()
        for _ in regs:
            self.one("POP", self.reg())

    def deep_stack(self):
        # 2040-2052 pushes take SP through the device addresses 0xE000-0xE00F.
        n = self.rng.randint(2040, 2052)
        count = self.reg()
        one = self.reg((count,))
        val = self.reg((count, one))
        down, up = self.label(), self.label()
        self.loadi(count, n)
        self.loadi(one, 1)
        self.place(down)
        self.one("PUSH", val)
        self.rr("ADD", val, one)
        self.rr("SUB", count, one)
        self.jump("JNZ", down)
        if self.subs:
            self.jump("CALL", self.rng.choice(self.subs))
        self.loadi(count, n)
        self.loadi(one, 1)
        self.place(up)
        self.one("POP", val)
        self.rr("SUB", count, one)
        self.jump("JNZ", up)

    def item(self):
        k = self.rng.random()
        if k < 0.36:
            self.simple()
        elif k < 0.48:
            self.branch()
        elif k < 0.53:
            self.flag_branch()
        elif k < 0.56:
            self.branch_run()
        elif k < 0.66:
            self.loop()
        elif k < 0.72:
            self.tight_loop()
        elif k < 0.82:
            self.stack()
        elif k < 0.86:
            self.next_hop()
        elif self.subs:
            self.jump("CALL", self.rng.choice(self.subs))
        else:
            self.simple()

    def subroutine(self, name, callees):
        self.place(name)
        for _ in range(self.rng.randint(1, 5)):
            k = self.rng.random()
            if 0.6 <= k < 0.8:
                self.stack()
            elif k >= 0.8 and callees:
                self.jump("CALL", self.rng.choice(callees))
            else:
                self.simple()
        self.bare("RET")
        if self.rng.random() < 0.6:
            self.unreachable()

    def fault(self, kind):
        rng = self.rng
        if kind == "div0":
            d = self.reg()
            self.loadi(d, 0)
            self.rr("DIV", self.reg(), d)
        elif kind == "illegal":
            op = rng.randrange(len(OPCODES), 64)
            self.items.append(("raw", op << 26 | rng.randrange(1 << 26), "undefined opcode 0x%02X" % op))
        elif kind in ("unaligned", "out_of_range"):
            base = self.reg()
            if kind == "unaligned":
                addr, off = DATA + 4 * rng.randrange(0x400), rng.choice([1, 2, 3, 5, -1, -2])
            else:
                addr, off = rng.choice([(0xFFFC, 4), (0x10000, 0), (-4, 0), (-0x80000, 0), (0x7FFFC, 0)])
            self.loadi(base, addr)
            if rng.random() < 0.5:
                self.asm("LOAD R%d, [R%d%+d]" % (self.reg(), base, off))
            else:
                self.asm("STORE [R%d%+d], R%d" % (base, off, self.reg()))
        elif kind == "bad_jump":
            op = rng.choice(["JMP", "CALL"])
            if rng.random() < 0.5:
                here = self.label()
                self.word(op, 0, 0, 2, "%s %s+2 (unaligned)" % (op, here), here)
                self.place(here)
            else:
                self.asm("%s %d" % (op, rng.choice([0x10000, -4, 0x7FFFC])))
        elif kind == "bad_return":
            r = self.reg()
            self.loadi(r, rng.choice([2, 6, 0x10000, 0x10002, -4]))
            self.one("PUSH", r)
            self.bare("RET")
        elif kind == "empty_stack":
            if rng.random() < 0.5:
                self.one("POP", self.reg())
            else:
                self.bare("RET")
        else:
            dev = self.reg()
            self.loadi(dev, MMIO)
            self.asm("STORE [R%d+12], R%d" % (dev, self.reg()))

    def render(self, header):
        where, addr = {}, 0
        for it in self.items:
            if it[0] == "label":
                where[it[1]] = addr
            else:
                addr += 4
        out = [header]
        for it in self.items:
            if it[0] == "label":
                out.append("%s:" % it[1])
            elif it[0] == "asm":
                out.append("        " + it[1])
            elif it[0] == "raw":
                out.append("        .word 0x%08X    ; %s" % (it[1], it[2]))
            else:
                _, op, rd, rs, imm, note, target = it
                if target is not None:
                    imm += where[target]
                w = OP[op] << 26 | rd << 23 | rs << 20 | (imm & 0xFFFFF)
                out.append("        .word 0x%08X    ; %s" % (w, note))
        return "\n".join(out) + "\n"


def generate(seed):
    rng = random.Random(seed)
    p = Program(rng)
    p.subs = ["sub%d" % i for i in range(1, rng.randint(0, 3) + 1)]
    n = rng.randint(10, 80)
    fault_at = rng.randrange(n) if rng.random() < 0.35 else -1
    fault = rng.choice(FAULTS)
    deep_at = rng.randrange(n) if rng.random() < 0.05 else -1
    for r in range(8):
        p.loadi(r, p.value())
    for i in range(n):
        if i == fault_at:
            p.fault(fault)
        if i == deep_at:
            p.deep_stack()
        p.item()
    for r in rng.sample(range(8), rng.randint(1, 4)):
        p.one("OUT", r)
    p.bare("HALT")
    for i, name in enumerate(p.subs):
        p.subroutine(name, p.subs[i + 1:])
    inputs = [rng.choice([0, 1, -1, 7, 2**31 - 1, -2**31, 2**32 - 1, rng.randint(-1000, 1000)])
              for _ in range(rng.randint(0, 6))]
    header = "; random program: python3 tools/randprog.py --seed %d --count 1 DIR" % seed
    return p.render(header), inputs


def main():
    ap = argparse.ArgumentParser(description="Write random assembly programs for the co-simulation.")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--count", type=int, default=1)
    ap.add_argument("outdir")
    args = ap.parse_args()
    os.makedirs(args.outdir, exist_ok=True)
    for seed in range(args.seed, args.seed + args.count):
        text, inputs = generate(seed)
        base = os.path.join(args.outdir, "rand_%05d" % seed)
        with open(base + ".asm", "w") as f:
            f.write(text)
        with open(base + ".in", "w") as f:
            f.write("".join("%d\n" % v for v in inputs))


if __name__ == "__main__":
    main()
