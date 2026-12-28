#!/usr/bin/env python3
"""Train a small ReLU network on MNIST for tools/mnist_mlp.py.

    python3 tools/mnist_train.py MNIST_DIR OUT_DIR [--hidden 32]

MNIST_DIR holds the four original files, such as train-images-idx3-ubyte.gz, from
https://ossci-datasets.s3.amazonaws.com/mnist/. Writes model.npz, train.npz and
test.npz to OUT_DIR. --hidden takes the hidden layers' sizes, such as 32,32.
Needs numpy.
"""

import argparse
import gzip
import os

import numpy as np

EPOCHS, BATCHES, RATE, DECAY = 24, 470, 2e-3, 2e-5


def read(directory, name, header):
    with gzip.open(os.path.join(directory, name)) as f:
        return np.frombuffer(f.read(), np.uint8, offset=header)


def forward(params, x):
    """Every layer's input, then the scores."""
    xs = [x]
    for i in range(0, len(params), 2):
        x = (np.maximum(x, 0) if i else x)
        xs[-1] = x
        x = x @ params[i] + params[i + 1]
        xs.append(x)
    return xs


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("mnist")
    ap.add_argument("out")
    ap.add_argument("--hidden", default="32")
    args = ap.parse_args()
    data = {}
    for part, name in (("train", "train"), ("test", "t10k")):
        images = read(args.mnist, f"{name}-images-idx3-ubyte.gz", 16).reshape(-1, 784)
        data[part] = (images / 255).astype(np.float32), read(args.mnist, f"{name}-labels-idx1-ubyte.gz", 8)
    x, y = data["train"]

    rng = np.random.default_rng(1)
    sizes = [784] + [int(h) for h in args.hidden.split(",") if h] + [10]
    params = []
    for a, b in zip(sizes, sizes[1:]):
        params += [rng.normal(0, (2 / a) ** 0.5, (a, b)).astype(np.float32), np.zeros(b, np.float32)]
    mean, var = [0 * p for p in params], [0 * p for p in params]
    step = 0
    for epoch in range(EPOCHS):
        rate = RATE / 2 * (1 + np.cos(np.pi * epoch / EPOCHS))
        for idx in np.array_split(rng.permutation(len(x)), BATCHES):
            *xs, scores = forward(params, x[idx])
            p = np.exp(scores - scores.max(1, keepdims=True))
            p /= p.sum(1, keepdims=True)
            p[np.arange(len(idx)), y[idx]] -= 1
            back = p / len(idx)
            step += 1
            for i in range(len(params) - 2, -1, -2):
                grads = xs[i // 2].T @ back + DECAY * params[i], back.sum(0)
                back = (back @ params[i].T) * (xs[i // 2] > 0)
                for j, g in zip((i, i + 1), grads):        # Adam
                    mean[j] += 0.1 * (g - mean[j])
                    var[j] += 0.001 * (g * g - var[j])
                    params[j] -= (rate * mean[j] / (1 - 0.9 ** step)
                                  / (np.sqrt(var[j] / (1 - 0.999 ** step)) + 1e-8))

    os.makedirs(args.out, exist_ok=True)
    np.savez(f"{args.out}/model.npz", **{f"{'wb'[i % 2]}{i // 2}": p for i, p in enumerate(params)})
    for part, (images, labels) in data.items():
        np.savez(f"{args.out}/{part}.npz", images=images, labels=labels)
        print(f"{part} accuracy {np.mean(forward(params, images)[-1].argmax(1) == labels):.2%}")


if __name__ == "__main__":
    main()
