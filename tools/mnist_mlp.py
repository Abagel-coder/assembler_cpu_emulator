#!/usr/bin/env python3
"""Quantize an MNIST network with hidden layers and time it with and without MAC4.

    make && python3 tools/mnist_mlp.py MODEL.npz TRAIN.npz TEST.npz [--images N] [--board [PORT]]

MODEL.npz holds w0, b0, w1, b1, ... as tools/mnist_train.py writes them; the hidden
layers use ReLU. TRAIN.npz and TEST.npz hold images (Nx784, 0 to 1) and labels.
Scales are picked on TRAIN alone. Generates three programs, all with one byte per
weight, so they fit the Tang Nano 9K's 48 KB of RAM:

    mac4    MAC4, two pixel words at a time
    pairs   two weights per MUL, two pixels at a time; needs coarser numbers, since
            every sum has to fit in 16 bits
    bytes   one weight per MUL, with exactly mac4's numbers

All three skip zeros. Runs each on N test images (default 200), requires emu's class
and scores to equal numpy's, and reports pipe's cycles for the static predictor.
--board also runs 20 images through tools/load.py on a simulated Tang Nano 9K, or
on the board at PORT, and requires emu's output. Needs numpy.
"""

import argparse
import os
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

import numpy as np

from mnist_bench import pack_bytes, pipe_cycles, run, sample_images

RAM_END = 0x8000        # the 9K has no RAM from here to 0xBFFF
LIMIT = 30000           # largest sum over TRAIN for 16-bit sums, some way under 32767
KINDS = ("mac4", "pairs", "bytes")
PAIR_ORDER = [1, 3, 0, 2]   # pairs packs the outputs of each four in this order


def pad(a, n, axis):
    """Zeros added at the end of an axis, up to a multiple of n."""
    width = [(0, 0)] * a.ndim
    width[axis] = (0, -a.shape[axis] % n)
    return np.pad(a, width)


class Net:
    """Integer weights: each layer is x @ w + b, then max(0, .) >> shift, at most ymax."""

    def __init__(self, ws, bs, images, pmax, wmax, shift, ymax, wrap16):
        self.pmax, self.shift, self.ymax, self.wrap16 = pmax, shift, ymax, wrap16
        self.w, self.b = [], []
        x = self.pixels(images)
        scale = np.full(784, float(pmax))        # x is about the real input times this
        for i, (w, b) in enumerate(zip(ws, bs)):
            w = w / scale[:, None]
            real = x @ w + b
            last = i == len(ws) - 1
            if last:
                s = np.full(w.shape[1], wmax / np.abs(w).max())
                if wrap16:
                    s = np.minimum(s, LIMIT / np.abs(real).max())
            else:                                # ReLU lets each unit have its own scale
                s = np.minimum(wmax / np.abs(w).max(0),
                               ymax * 2.0 ** shift / np.maximum(real.max(0), 1e-6))
                if wrap16:
                    s = np.minimum(s, LIMIT / np.abs(real).max(0))
            self.w.append(np.rint(w * s).astype(np.int64))
            self.b.append(np.rint(b * s).astype(np.int64))
            if not last:
                x, scale = self.layer(i, x)[1], s / 2.0 ** shift

    def pixels(self, images):
        return np.rint(images * self.pmax).astype(np.int64)

    def layer(self, i, x):
        """The sums, as the program holds them, and the next layer's input."""
        s = (x.astype(np.float64) @ self.w[i]).astype(np.int64) + self.b[i]
        if self.wrap16:
            s = (s + 0x8000 & 0xFFFF) - 0x8000
        return s, np.minimum(np.maximum(s, 0) >> self.shift, self.ymax)

    def scores(self, images):
        x = self.pixels(images)
        for i in range(len(self.w)):
            s, x = self.layer(i, x)
        return s


def choose(ws, bs, images, labels, wrap16):
    """The scales with the best accuracy on the training images."""
    if wrap16:   # 15 - shift bits of output, so a sum that fits never needs clamping
        options = [(p, w, s, (1 << 15 - s) - 1) for p in (7, 15, 31) for w in (63, 127)
                   for s in (9, 10, 11)]
    else:
        options = [(127, 127, s, 127) for s in range(7, 13)]
    best = None
    for o in options:
        net = Net(ws, bs, images, *o, wrap16)
        acc = np.mean(net.scores(images).argmax(1) == labels)
        if best is None or acc > best[0]:
            best = acc, net
    return best[1]


class Program:
    """One kernel with its weights; source(image) adds an image."""

    def __init__(self, kind, net, directory):
        self.kind, self.net, self.dir = kind, net, directory
        self.code, self.data, self.top = [], [], RAM_END
        self.const = {}
        n = len(net.w)
        order = np.arange(784)
        w_at, acc_at, x_at = [], [], []
        for i in range(n):                       # weights first, then the rest below them
            w, b = net.w[i][order], net.b[i]
            w = pad(pad(w, 4, 0), 4, 1) if kind != "mac4" else pad(w, 4, 0)
            nout = w.shape[1]
            if kind == "mac4":                   # one word per output and pixel word
                words = pack_bytes(w.reshape(-1, 4, nout).transpose(0, 2, 1))
            else:                                # one byte per output and pixel, plus 128
                words = pack_bytes(w + 128)
            w_at.append(self.place(words.ravel()))
            b = pad(b, 4, 0)
            if kind == "pairs":
                b = b.reshape(-1, 2, 2)          # units (0,1),(2,3) -> lanes (0,2),(1,3)
                b = b.reshape(-1, 4)[:, [0, 2, 1, 3]].reshape(-1, 2) @ np.array([1, 65536])
            acc_at.append(self.place(b))
            if i:
                x_at.append(self.place(np.append(np.zeros(len(w) // 4, np.int64), -1)))
            else:
                x_at.append(None)
            order = np.arange(net.w[i].shape[1])
            if kind == "pairs" and i < n - 1:
                order = (order.reshape(-1, 4)[:, PAIR_ORDER]).ravel()
        x_at[0] = self.image_at = self.place(np.zeros(0), 197)
        self.score_at = self.place(np.zeros(10, np.int64)) if kind == "pairs" else acc_at[-1]

        for i in range(n):
            nout = net.w[i].shape[1]
            nout += -nout % 4 if kind != "mac4" else 0
            self.scan(i, x_at[i], nout)
            getattr(self, "work_" + kind)(i, w_at[i], acc_at[i], nout)
            if i < n - 1:
                (self.relu_pairs if kind == "pairs" else self.relu)(i, acc_at[i], x_at[i + 1], nout)
        if kind == "pairs":
            self.split_scores(acc_at[-1])
        self.argmax()

    def place(self, words, size=None):
        self.top -= 4 * (len(words) if size is None else size)
        if size is None:
            self.data.append((self.top, words))
        return self.top

    def word(self, value):
        """The address of a constant."""
        if value not in self.const:
            self.const[value] = self.place(np.array([value]))
        return self.const[value]

    def emit(self, text):
        for line in text.strip().splitlines():
            for part in line.split("|"):
                self.code.append(part.strip())

    def scan(self, i, x, nout):
        """Push the offset of the weights and the value of every nonzero input, on
        top of three zeros that end the list."""
        self.emit("LOADI R0, 0\n" + "PUSH R0\n" * 6 + f"LOADI R3, 0 | LOADI R6, {nout}")
        if self.kind == "mac4":
            self.emit(f"""
                LOADI R1, 4
                scan{i}: | LOAD R5, [R3+{x}] | ADD R3, R1 | OR R5, R5 | JZ scan{i} | JL scanned{i}
                MOV R4, R3 | MUL R4, R6 | PUSH R4 | PUSH R5 | JMP scan{i}
                scanned{i}:""")
            return
        self.emit(f"""
            LOADI R7, 255 | LOADI R2, 0
            scan{i}: | LOADI R1, 4
            zero{i}: | LOAD R5, [R3+{x}] | ADD R3, R1 | OR R5, R5 | JZ zero{i} | JL scanned{i}
            MOV R4, R3 | MUL R4, R6 | LOADI R1, 8""")
        for b in range(4):
            self.emit(f"""
                MOV R0, R5 | AND R0, R7 | JZ skip{i}_{b} | PUSH R4 | PUSH R0 | ADD R2, R0
                skip{i}_{b}:""")
            if b < 3:
                self.emit("ADD R4, R6 | SHR R5, R1")
        scale = 128 * 65537 if self.kind == "pairs" else 128
        self.emit(f"JMP scan{i} | scanned{i}: | LOADI R0, 0 | LOAD R1, [R0+{self.word(scale)}]"
                  f"| MUL R2, R1 | STORE [R0+{self.fix(i)}], R2")

    def fix(self, i):
        """Where layer i keeps 128 times the sum of its inputs, which the bytes add."""
        return self.word(-1000 - i)

    def work_mac4(self, i, w, acc, nout):
        w -= 4 * nout
        self.emit(f"""
            LOADI R7, 0
            work{i}: | POP R3 | POP R5 | OR R3, R3 | JZ done{i} | POP R4 | POP R6""")
        for k in range(0, 4 * nout, 4):
            self.emit(f"""
                LOAD R0, [R7+{acc + k}] | LOAD R1, [R5+{w + k}] | LOAD R2, [R6+{w + k}]
                MAC4 R0, R3, R1 | MAC4 R0, R4, R2 | STORE [R7+{acc + k}], R0""")
        self.emit(f"JMP work{i} | done{i}:")

    def work_pairs(self, i, w, acc, nout):
        w -= 4 * nout
        acc -= 8
        self.emit(f"""
            LOADI R2, 0 | LOAD R7, [R2+{self.word(0x00FF00FF)}] | LOADI R2, 8
            work{i}: | POP R3 | POP R5 | OR R3, R3 | JZ done{i} | POP R4 | POP R6""")
        for k in range(0, nout, 4):
            for a, shift in ((acc + 2 * k, ""), (acc + 2 * k + 4, "SHR R1, R2 |")):
                self.emit(f"""
                    LOAD R1, [R5+{w + k}] | LOAD R0, [R2+{a}] | {shift} AND R1, R7
                    MUL R1, R3 | ADD R0, R1 | LOAD R1, [R6+{w + k}] | {shift} AND R1, R7
                    MUL R1, R4 | ADD R0, R1 | STORE [R2+{a}], R0""")
        self.emit(f"JMP work{i} | done{i}:")

    def work_bytes(self, i, w, acc, nout):
        w -= 4 * nout
        acc -= 8
        self.emit(f"""
            LOADI R7, 255 | LOADI R6, 8
            work{i}: | POP R3 | POP R5 | OR R3, R3 | JZ done{i}""")
        for k in range(nout):
            a = acc + 4 * k
            if k % 4 == 0:
                self.emit(f"LOAD R1, [R5+{w + k}]")
            else:
                self.emit("SHR R1, R6")
            if k % 4 == 3:
                self.emit(f"LOAD R0, [R6+{a}] | MUL R1, R3 | ADD R0, R1 | STORE [R6+{a}], R0")
            else:
                self.emit(f"LOAD R0, [R6+{a}] | MOV R2, R1 | AND R2, R7 | MUL R2, R3"
                          f"| ADD R0, R2 | STORE [R6+{a}], R0")
        self.emit(f"JMP work{i} | done{i}:")

    def relu(self, i, acc, x, nout):
        acc -= 8
        self.emit(f"LOADI R3, 127 | LOADI R5, {self.net.shift} | LOADI R6, 8")
        fix = self.kind == "bytes"
        if fix:
            self.emit(f"LOAD R7, [R6+{self.fix(i) - 8}]")
        late = []
        for k in range(nout):
            u = 4 * (k // 4) + 3 - k % 4         # the top byte first
            t = f"{i}_{u}"
            self.emit(f"""
                LOAD R0, [R6+{acc + 4 * u}] | SHL R2, R6 | {"SUB R0, R7" if fix else "OR R0, R0"}
                JL neg{t} | SHR R0, R5 | MOV R1, R3 | SUB R1, R0 | JL big{t}
                fit{t}: | OR R2, R0 | neg{t}:""")
            late.append(f"big{t}: | MOV R0, R3 | JMP fit{t}")
            if k % 4 == 3:
                self.emit(f"STORE [R6+{x - 8 + k - 3}], R2")
        self.emit(f"JMP next{i}\n" + "\n".join(late) + f"\nnext{i}:")

    def relu_pairs(self, i, acc, x, nout):
        self.emit(f"""
            LOADI R3, 8 | LOADI R4, {16 + self.net.shift} | LOADI R5, 16 | LOADI R7, 0x8000
            LOAD R6, [R5+{self.fix(i) - 16}]""")
        for k in range(0, nout, 2):
            self.emit(f"""
                LOAD R0, [R5+{acc - 16 + 2 * k}] | SHL R2, R3 | SUB R0, R6
                MOV R1, R0 | ADD R1, R7 | JL high{i}_{k} | SHR R1, R4 | OR R2, R1
                high{i}_{k}: | SHL R2, R3 | MOV R1, R0 | SHL R1, R5 | JL low{i}_{k}
                SHR R1, R4 | OR R2, R1 | low{i}_{k}:""")
            if k % 4 == 2:
                self.emit(f"STORE [R5+{x - 16 + k - 2}], R2")

    def split_scores(self, acc):
        """The ten scores, each in the top half of a word."""
        i = len(self.net.w) - 1
        self.emit(f"LOADI R5, 16 | LOADI R7, 0x8000 | LOAD R6, [R5+{self.fix(i) - 16}]")
        for k in range(0, 12, 2):
            low = 4 * (k // 4) + k % 4 // 2
            self.emit(f"LOAD R0, [R5+{acc - 16 + 2 * k}] | MOV R1, R7 | SUB R0, R6")
            if low + 2 < 10:
                self.emit(f"""ADD R1, R0 | SHR R1, R5 | SHL R1, R5
                    STORE [R5+{self.score_at - 16 + 4 * (low + 2)}], R1""")
            self.emit(f"SHL R0, R5 | STORE [R5+{self.score_at - 16 + 4 * low}], R0")

    def argmax(self):
        a = self.score_at
        self.emit(f"""
            LOADI R5, 4 | LOADI R4, 0 | LOADI R2, 0 | LOAD R1, [R4+{a}]
            best: | ADD R4, R5 | LOADI R6, 40 | SUB R6, R4 | JZ print
            LOAD R0, [R4+{a}] | MOV R6, R1 | SUB R6, R0 | JL better | JMP best
            better: | MOV R1, R0 | MOV R2, R4 | JMP best
            print: | LOADI R0, 2 | SHR R2, R0 | OUT R2""")

    def source(self, image, dump):
        """The program; dump also prints the scores."""
        lines = list(self.code)
        if dump:
            lines.append("LOADI R7, 0")
            lines += [t for k in range(10) for t in (f"LOAD R0, [R7+{self.score_at + 4 * k}]", "OUT R0")]
        lines.append("HALT")
        size = 4 * sum(bool(t) and not t.endswith(":") for t in lines)
        if size > self.top:
            raise SystemExit(f"{self.kind}: {size} bytes of code don't fit below {self.top:#x}")
        words = np.append(pack_bytes(self.net.pixels(image)), -1)
        for at, ws in sorted(self.data + [(self.image_at, words)], key=lambda d: d[0]):
            lines.append(f".org {at:#x}")
            lines += [f".word {v & 0xFFFFFFFF:#x}" for v in ws.tolist()]
        return "\n".join(lines) + "\n"

    def build(self, image, name, dump):
        path = f"{self.dir}/{self.kind}_{name}"
        with open(path + ".asm", "w") as f:
            f.write(self.source(image, dump))
        run("build/asm", path + ".asm", "-o", path + ".bin")
        os.remove(path + ".asm")
        return path + ".bin"

    def measure(self, image, index):
        """Instructions and cycles, once emu has printed numpy's class and scores."""
        s = self.net.scores(image[None])[0]
        path = self.build(image, f"{index}_dump", True)
        got = [int(v) for v in run("build/emu", path).stdout.split("\n")[:11]]
        os.remove(path)
        scores = np.array(got[1:])
        want = s << 16 if self.kind == "pairs" else s
        # bytes leaves 128 times the sum of the last inputs in every score
        off = scores[0] - want[0] if self.kind == "bytes" else 0
        if got[0] != s.argmax() or ((scores - want - off) & 0xFFFFFFFF).any():
            raise SystemExit(f"{self.kind}, image {index}: {got}; numpy says {s.argmax()}, {want}")
        path = self.build(image, index, False)
        r = pipe_cycles(path)
        os.remove(path)
        return r


def board_check(port, programs, images, sample):
    """Whether every program's output on the board equals emu's."""
    ok = True
    for p in programs:
        same = 0
        for i in sample:
            path = p.build(images[i], f"{i}_board", True)
            r = subprocess.run([sys.executable, "tools/load.py", port, path],
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            same += r.returncode == 0 and r.stdout == run("build/emu", path).stdout
        print(f"board {'OK  ' if same == len(sample) else 'FAIL'} {p.kind:6} "
              f"{same} of {len(sample)} images match emu", flush=True)
        ok &= same == len(sample)
    return ok


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("model")
    ap.add_argument("train")
    ap.add_argument("test")
    ap.add_argument("--images", type=int, default=200)
    ap.add_argument("--board", nargs="?", const="", metavar="PORT")
    args = ap.parse_args()
    m = np.load(args.model)
    ws = [m[f"w{i}"].astype(np.float64) for i in range(len(m.files) // 2)]
    bs = [m[f"b{i}"].astype(np.float64) for i in range(len(ws))]
    train, test = np.load(args.train), np.load(args.test)
    images, labels = test["images"], test["labels"]

    x = images
    for i, (w, b) in enumerate(zip(ws, bs)):
        x = (np.maximum(x, 0) if i else x) @ w + b
    shape = "-".join(str(n) for n in [784] + [len(b) for b in bs])
    print(f"{shape}, {sum(w.size + b.size for w, b in zip(ws, bs))} parameters, "
          f"float accuracy {np.mean(x.argmax(1) == labels):.2%} of {len(images)}")

    tmp = tempfile.TemporaryDirectory()
    nets = {k: choose(ws, bs, train["images"], train["labels"], k) for k in (False, True)}
    programs = [Program(k, nets[k == "pairs"], tmp.name) for k in KINDS]
    picked = np.linspace(0, len(images) - 1, args.images).astype(int).tolist()
    print(f"{'':8}{'accuracy':>10}{'instructions':>14}{'cycles':>9}{'vs. mac4':>10}{'code bytes':>12}")
    base = None
    for p in programs:
        with ThreadPoolExecutor(os.cpu_count()) as pool:
            r = np.array(list(pool.map(lambda i: p.measure(images[i], i), picked)))
        n = p.net
        acc = np.mean(n.scores(images).argmax(1) == labels)
        ins, cyc = r.mean(0)
        base = base or cyc
        code = 4 * sum(bool(t) and not t.endswith(":") for t in p.code)
        print(f"{p.kind:8}{acc:10.2%}{ins:14.0f}{cyc:9.0f}{cyc / base:9.2f}x{code:12}"
              f"   pixels 0..{n.pmax}, hidden 0..{n.ymax}, shift {n.shift}")
    print(f"means over {len(picked)} test images; class and scores equal numpy's on each")

    if args.board is not None:
        sim, port = None, args.board
        try:
            if not port:
                sim = subprocess.Popen([os.environ.get("SOC_PTY", "build/soc_pty_tangnano9k")],
                                       stdout=subprocess.PIPE, text=True)
                port = sim.stdout.readline().strip()
            sys.exit(not board_check(port, programs, images, sample_images(labels)))
        finally:
            if sim:
                sim.kill()
                sim.wait()


if __name__ == "__main__":
    main()
