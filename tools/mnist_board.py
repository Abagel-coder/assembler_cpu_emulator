#!/usr/bin/env python3
"""Classify 20 MNIST images on the SoC, with and without MAC4, and compare with emu.

    make && python3 tools/mnist_board.py MODEL.npz TEST.npz [--port PORT] [--kernels A,B]

MODEL.npz and TEST.npz are as for tools/mnist_bench.py. Runs each kernel in
bench/mnist/ on the first two test images of each digit through tools/load.py. What
comes back, the class and the register dump, has to equal emu's stdout byte for
byte, and the class has to equal numpy's. Exits with status 1 if any run differs.

PORT is the serial port of a board running the SoC. Without it, the script starts
$SOC_PTY (default build/soc_pty_tangnano9k, which make builds by that name), a
board in simulation, and uses that. Needs numpy.
"""

import argparse
import os
import subprocess
import sys

from mnist_bench import BUILD, KERNELS, Model, build, load_data, run, sample_images

MAC4_KERNELS = ("packed", "packed_skip")


def check(port, kernel, model, layout, index, timeout):
    """None if the board matches emu and numpy, else what went wrong."""
    path = build(kernel, model, layout, index)[1] + ".bin"
    want = run("build/emu", path).stdout
    if int(want.split("\n")[0]) != model.classes[index]:
        return f"emu says class {want.split()[0]}, numpy {model.classes[index]}"
    r = subprocess.run([sys.executable, "tools/load.py", port, path, "--timeout", str(timeout)],
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if r.returncode:
        return r.stderr.decode(errors="replace").strip()
    if r.stdout != want.encode():
        got = r.stdout.decode(errors="replace")
        return f"the board sent {got!r}, emu {want!r}"
    return None


def main():
    ap = argparse.ArgumentParser(description="Compare the MNIST kernels on the SoC with emu.")
    ap.add_argument("model")
    ap.add_argument("test")
    ap.add_argument("--port")
    ap.add_argument("--kernels", default=",".join(KERNELS))
    ap.add_argument("--timeout", type=float, default=60.0, help="seconds per run")
    args = ap.parse_args()
    kernels = args.kernels.split(",")
    for k in kernels:
        if k not in KERNELS:
            ap.error(f"no kernel {k}: pick from {', '.join(KERNELS)}")

    w, b, images, labels = load_data(args.model, args.test)
    sample = sample_images(labels)
    os.makedirs(BUILD, exist_ok=True)

    board, port = None, args.port
    failed = False
    try:
        if port is None:
            board = subprocess.Popen([os.environ.get("SOC_PTY", "build/soc_pty_tangnano9k")],
                                     stdout=subprocess.PIPE, text=True)
            port = board.stdout.readline().strip()
            if not port:
                sys.exit("the simulated board did not start")
        print(f"{'simulated board' if board else port}, test images {sample}")
        for k in kernels:
            p, q, layout = KERNELS[k]
            model = Model(w, b, images, p, q)
            errors = [(i, e) for i in sample
                      if (e := check(port, k, model, layout, i, args.timeout))]
            failed |= bool(errors)
            print(f"{'FAIL' if errors else 'OK':5}{k:12}{'MAC4' if k in MAC4_KERNELS else '-':6}"
                  f"{len(sample) - len(errors)} of {len(sample)} images match", flush=True)
            if errors:
                print(f"     image {errors[0][0]}: {errors[0][1]}")
    finally:
        if board:
            board.kill()
            board.wait()
    sys.exit(failed)


if __name__ == "__main__":
    main()
