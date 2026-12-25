#!/usr/bin/env python3
"""Run a program on the SoC (rtl/soc.v) through its serial port.

    python3 tools/load.py PORT program.bin [input.txt] [--timeout SECONDS]

PORT is the serial device of a board running the SoC (115200 baud, 8N1), or the
pseudo-terminal that build/soc_pty prints. The script sends 'L', the word count,
the program's words up to its last nonzero one, the console input's length and
the input, all little-endian. It then copies what the SoC sends back to stdout,
up to the 0x00 that ends the run: the program's output, then emu's register
dump. It exits with status 1 if no 0x00 comes within the timeout (default 60
seconds after the upload). It warns if the console input is longer than the
smallest board keeps. Needs macOS or Linux.
"""

import argparse
import os
import select
import sys
import termios
import time
import tty

RAM_WORDS = 16384   # 64 KB
INPUT_9K, INPUT_20K = 256, 1024   # bytes of console input each board keeps


def open_port(path):
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY)
    tty.setraw(fd)
    attrs = termios.tcgetattr(fd)
    attrs[2] |= termios.CLOCAL | termios.CREAD
    attrs[4] = attrs[5] = termios.B115200
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    termios.tcflush(fd, termios.TCIOFLUSH)   # drop anything left from an earlier run
    return fd


def program_words(path):
    with open(path, "rb") as f:
        data = f.read()
    if len(data) > 4 * RAM_WORDS:
        sys.exit("%s is larger than the SoC's 64 KB of RAM" % path)
    data += bytes(-len(data) % 4)
    while data.endswith(bytes(4)):
        data = data[:-4]
    return data


def main():
    ap = argparse.ArgumentParser(description="Run a program on the SoC through its serial port.")
    ap.add_argument("port")
    ap.add_argument("program")
    ap.add_argument("input", nargs="?")
    ap.add_argument("--timeout", type=float, default=60.0)
    args = ap.parse_args()

    words = program_words(args.program)
    console = b""
    if args.input:
        with open(args.input, "rb") as f:
            console = f.read()
    if len(console) > 0xFFFF:
        sys.exit("the console input is longer than 65535 bytes")
    if len(console) > INPUT_9K:
        print("load.py: the console input is %d bytes; a Tang Nano 9K reads only the first %d, "
              "a 20K the first %d" % (len(console), INPUT_9K, INPUT_20K), file=sys.stderr)

    message = (b"L" + (len(words) // 4).to_bytes(2, "little") + words +
               len(console).to_bytes(2, "little") + console)
    fd = open_port(args.port)
    sent = memoryview(message)
    while sent:
        sent = sent[os.write(fd, sent):]
    termios.tcdrain(fd)

    deadline = time.monotonic() + args.timeout
    out = sys.stdout.buffer
    while True:
        left = deadline - time.monotonic()
        if left <= 0:
            sys.exit("load.py: no end of run from the SoC within %g seconds" % args.timeout)
        if not select.select([fd], [], [], left)[0]:
            continue
        chunk = os.read(fd, 4096)
        if not chunk:
            sys.exit("load.py: %s closed" % args.port)
        end = chunk.find(b"\0")
        out.write(chunk if end < 0 else chunk[:end])
        out.flush()
        if end >= 0:
            return


if __name__ == "__main__":
    main()
