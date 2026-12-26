#!/usr/bin/env python3
"""Quantize an MNIST linear classifier and time it on emu and pipe.

    make && python3 tools/mnist_bench.py MODEL.npz TEST.npz

MODEL.npz holds w (784x10) and b (10); TEST.npz holds images (Nx784, 0 to 1) and
labels. Prints the accuracy of the float and quantized models, runs each kernel in
bench/mnist/ on the first two test images of each digit, requires the printed
class and all ten scores to equal numpy's, and reports pipe's cycles and where
they go (MAC4 counts as multiply). Cycles are for the static predictor, as on the Tang Nano 9K. Needs numpy.
"""

import argparse
import os
import re
import subprocess

import numpy as np

SCORES, IMAGE, WEIGHTS = 0x200, 0x250, 0x580
BUILD = "build/mnist"

# kernel -> (pixel scale, largest weight, weight layout)
KERNELS = {
    "plain":       (127, 127, "bytes+128"),
    "skip":        (127, 127, "bytes+128"),
    "skip_words":  (127, 127, "words"),
    "skip_pairs":  (4, 31, "pairs"),
    "packed":      (127, 127, "bytes"),
    "packed_skip": (127, 127, "bytes"),
}
GROUPS = ["multiply", "add", "load", "store", "unpack", "loop", "final", "stalls"]


class Model:
    def __init__(self, w, b, images, pixel_scale, weight_max):
        scale = weight_max / np.abs(w).max()
        self.pixels = np.rint(images * pixel_scale).astype(np.int64)
        self.weights = np.rint(w * scale).astype(np.int64)
        self.bias = np.rint(b * scale * pixel_scale).astype(np.int64)
        self.scores = self.pixels @ self.weights + self.bias
        self.classes = self.scores.argmax(1)


def pack_bytes(a):
    """(..., 4n) byte values -> (..., n) little-endian words."""
    a = (a & 0xFF).reshape(*a.shape[:-1], -1, 4)
    return (a << np.array([0, 8, 16, 24])).sum(-1)


def data_words(model, layout, index):
    """The words at SCORES, IMAGE and WEIGHTS."""
    w, bias = model.weights, model.bias
    if layout.startswith("bytes"):   # word j, class k holds pixels 4j to 4j+3
        w = pack_bytes(w.reshape(196, 4, 10).transpose(0, 2, 1) + (128 if layout == "bytes+128" else 0))
    elif layout == "pairs":
        w, bias = (a[..., 1::2] * 65536 + a[..., ::2] for a in (w, bias))
    return bias, np.append(pack_bytes(model.pixels[index]), -1), w.ravel()


def expected_scores(model, layout, index):
    """The scores the kernel compares, as unsigned words."""
    s = model.scores[index]
    if layout == "bytes+128":
        s = s + 128 * model.pixels[index].sum()
    elif layout == "pairs":
        s = s * 65536
    return (s & 0xFFFFFFFF).tolist()


def run(*cmd):
    r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if r.returncode:
        raise SystemExit(f"{' '.join(cmd)}: {r.stderr}")
    return r


def label_address(source, label):
    """Kernels start at 0 and hold only labels and instructions."""
    addr = 0
    for line in source.splitlines():
        line = line.split(";")[0].strip()
        if line.startswith(label + ":"):
            return addr
        if line and not line.endswith(":"):
            addr += 4
    raise SystemExit(f"no label {label}")


TRACE = re.compile(r"PC=(\w+)  (\w+) +rd=(\d) rs=(\d) imm=(-?\d+) +\| (.*) SP=")


def trace(binary):
    """[(pc, op, rd, rs, registers before)] and the class the program printed."""
    r = run("build/emu", "--trace", binary)
    steps = [(int(m[1], 16), m[2], int(m[3]), int(m[4]),
              [int(v.split("=")[1]) for v in m[6].split()]) for m in TRACE.finditer(r.stderr)]
    return steps, int(r.stdout.split("\n")[0])


def group(op, rd):
    if op == "MAC4" or (op == "MUL" and rd == 1):
        return "multiply"
    if op == "ADD" and rd == 2:
        return "add"
    if op in ("LOAD", "STORE"):
        return op.lower()
    if op in ("SHR", "AND") or (op == "MOV" and rd == 0):
        return "unpack"
    return "loop"


def pipe_cycles(binary):
    f = run("build/pipe", "--csv", "--predictor", "static", binary).stdout.split(",")
    return int(f[5]), int(f[12])


def load_data(model_path, test_path):
    """Weights, biases, images and labels."""
    m, t = np.load(model_path), np.load(test_path)
    return (m["w"].astype(np.float64), m["b"].astype(np.float64),
            t["images"].astype(np.float64), t["labels"])


def sample_images(labels):
    """The first two test images of each digit."""
    return sorted(i for d in range(10) for i in np.flatnonzero(labels == d)[:2].tolist())


def build(kernel, model, layout, index):
    """Assemble a kernel with its weights and one image: the source and the path without .bin."""
    with open(f"bench/mnist/{kernel}.asm") as f:
        source = f.read()
    path = f"{BUILD}/{kernel}_{index}"
    with open(path + ".asm", "w") as f:
        f.write(source)
        for org, words in zip((SCORES, IMAGE, WEIGHTS), data_words(model, layout, index)):
            f.write(f"\n.org {org:#x}\n")
            f.writelines(f".word {v & 0xFFFFFFFF:#x}\n" for v in words.tolist())
    run("build/asm", path + ".asm", "-o", path + ".bin")
    return source, path


def measure(kernel, model, layout, index):
    source, path = build(kernel, model, layout, index)
    instructions, cycles = pipe_cycles(path + ".bin")
    counts = dict.fromkeys(GROUPS, 0)
    counts["stalls"] = cycles - instructions

    steps, printed = trace(path + ".bin")
    if len(steps) != instructions:
        raise SystemExit(f"{path}: emu ran {len(steps)} instructions, pipe {instructions}")
    done = label_address(source, "done")
    scores = []
    for i, (pc, op, rd, rs, _) in enumerate(steps):
        counts["final" if pc >= done else group(op, rd)] += 1
        if pc >= done and op == "LOAD" and rs == 4:
            scores.append(steps[i + 1][4][rd])
    if printed != model.classes[index] or scores != expected_scores(model, layout, index):
        raise SystemExit(f"{path}: class {printed}, scores {scores}; numpy says "
                         f"{model.classes[index]}, {expected_scores(model, layout, index)}")
    return cycles, counts


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("model")
    ap.add_argument("test")
    args = ap.parse_args()
    w, b, images, labels = load_data(args.model, args.test)
    os.makedirs(BUILD, exist_ok=True)

    n = len(images)
    print(f"float accuracy: {np.mean((images @ w + b).argmax(1) == labels):.2%} of {n}")
    models = {}
    for p, q in dict.fromkeys(k[:2] for k in KERNELS.values()):
        x = models[p, q] = Model(w, b, images, p, q)
        words = (x.pixels.reshape(n, 196, 4) > 0).any(2).sum(1)
        print(f"pixels 0..{p}, weights +-{q}: {np.mean(x.classes == labels):.2%}, "
              f"scores {x.scores.min()}..{x.scores.max()}, per image "
              f"{(x.pixels > 0).sum(1).mean():.1f} of 784 pixels and {words.mean():.1f} of 196 "
              "pixel words nonzero")

    sample = sample_images(labels)
    print(f"\ntest images {sample}\n")
    print(f"{'mean cycles':20}{'total':>8}" + "".join(f"{g:>10}" for g in GROUPS)
          + f"{'all images':>12}{'fit error':>11}")
    for kernel, (p, q, layout) in KERNELS.items():
        model = models[p, q]
        runs = [measure(kernel, model, layout, i) for i in sample]
        cycles = np.array([r[0] for r in runs], dtype=float)
        # Cycles are linear in these counts, so the sample gives the mean over every image.
        px = model.pixels.reshape(n, 196, 4) > 0
        used = np.where(px.any(2), 4 - px[:, :, ::-1].argmax(2), 0)
        features = np.stack([np.ones(n), px.any(2).sum(1), used.sum(1), px.sum((1, 2))], 1)
        fit = np.linalg.lstsq(features[sample], cycles, rcond=None)[0]
        error = np.abs(features[sample] @ fit - cycles).max()
        print(f"{kernel:20}{cycles.mean():8.0f}"
              + "".join(f"{np.mean([r[1][g] for r in runs]):10.0f}" for g in GROUPS)
              + f"{(features @ fit).mean():12.0f}{error:11.1f}")


if __name__ == "__main__":
    main()
