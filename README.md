# Custom ISA — Assembler, Emulator & Microarchitecture Simulator

A toolchain and cycle-accurate performance model for a custom 32-bit instruction
set, written in C11 with no dependencies beyond libc. A C-subset compiler, an
assembler, and an emulator form a source → assembly → binary → execution stack:

- **`mcc`** — C-subset compiler (`int`, pointers, arrays, globals, functions,
  recursion) emitting assembly; see [C compiler](#c-compiler)
- **`asm`** — two-pass assembler (labels, directives, error checking)
- **`emu`** — functional emulator with trace mode and instruction-throughput stats
- **`disasm`** — disassembler (binary → assembly, round-trip verified)
- **`dbg`** — interactive step debugger with a full-screen terminal dashboard
  (live registers/flags, disassembly around PC, memory, and program output) and
  single-key step/continue/breakpoint controls; falls back to a line REPL when
  input is piped
- **`pipe`** — microarchitecture simulator: a structural 5-stage pipeline with
  hazard detection, forwarding, static/bimodal/gshare predictors with 2- and
  3-way tournament choosers, a configurable cache hierarchy, in-order superscalar
  issue (1–4 wide), and a Tomasulo-style out-of-order engine, reporting CPI, IPC,
  MPKI, miss rate, and AMAT
- **`rtl/`** — Verilog implementations of the ISA: a single-cycle core and a
  five-stage pipeline with `pipe`'s branch predictors and L1 caches that takes
  exactly the cycles `pipe` predicts, both checked against `emu`, and an SoC
  around the pipeline that builds for the Tang Nano 20K and 9K FPGA boards; see
  [Verilog cores](#verilog-cores)

![from C source to hardware](docs/toolchain.svg)

```
  program.asm ──▶ [ asm ] ──▶ program.bin ──┬──▶ [ emu ]    functional run + MIPS
                  2-pass                     ├──▶ [ disasm ] binary → assembly
                                             └──▶ [ pipe ]   pipeline + bpred + caches
```

## Build & test

```sh
make            # builds mcc, asm, emu, disasm, dbg, pipe, bin2hex into build/
make test       # CPU, assembler, integration, pipeline, compiler, debugger, and round-trip suites
make rtl-test   # Verilog cores vs. emu on every example (needs Icarus Verilog)
make rtl-cosim  # Verilog cores and emu's core in lockstep, plus random programs (needs Verilator)
make soc-test   # the SoC, loaded and run over its serial port, vs. emu (needs Icarus Verilog)
make board-test # tools/load.py running every example on a simulated board, vs. emu (needs Verilator)
make fpga       # Tang Nano 20K bitstream, or BOARD=tangnano9k (needs Yosys, nextpnr-himbaechel, gowin_pack)
```

## Quick start

```sh
./build/asm examples/bubble_sort.asm -o bs.bin
./build/emu --stats bs.bin                  # run; print instruction count + MIPS
./build/disasm bs.bin                        # annotated disassembly
./build/dbg bs.bin                           # interactive step debugger
./build/pipe bs.bin                          # full pipeline/predictor/cache report
./build/pipe --predictor gshare --l1d 2048:4:32 bs.bin --csv   # one configured run

./build/mcc examples/fib.c -o fib.asm        # compile C to assembly
./build/mcc --ast examples/fib.c             # print the parsed AST instead
./build/asm fib.asm -o fib.bin && ./build/emu fib.bin
```

---

## Instruction set architecture

32-bit fixed-width instructions: 6-bit opcode, two 3-bit register fields, 20-bit
sign-extended immediate. Registers `R0`–`R7`, `PC`, `SP`, and `FLAGS` (Zero,
Carry, Overflow, Negative). Memory is 64 KB, byte-addressable, little-endian;
the stack grows down from the top. Word accesses (instruction fetch, `LOAD`/`STORE`,
and the stack) must be 4-byte aligned and inside memory; any other address halts
the CPU with an error. Shift counts use the low 5 bits of the source register.

Addresses `0xE000`–`0xE00F` are memory-mapped device registers: `LOAD`/`STORE`
there reach devices instead of RAM — `0xE000` prints a decimal integer, `0xE004`
prints a byte as a character, `0xE008` reads an integer, `0xE00C` halts.
`PUSH`/`POP`/`CALL`/`RET` always use RAM.

| Category         | Mnemonics                                       |
|------------------|-------------------------------------------------|
| Arithmetic/logic | ADD SUB MUL DIV AND OR XOR NOT SHL SHR          |
| Data movement    | MOV LOAD STORE LOADI PUSH POP                   |
| Control flow     | JMP JZ JNZ JG JL CALL RET                       |
| System           | NOP HALT IN OUT                                 |

```asm
        LOADI R0, 5        ; immediate (decimal or 0x hex, may be negative)
loop:                      ; label
        LOAD  R1, [R2+4]   ; base + offset memory access
        JNZ   loop         ; labels resolve to addresses
.org 256
arr:    .word 42           ; data directive
```

---

## C compiler

`mcc` compiles a C subset to assembly for this ISA; `asm` turns the output into a
binary for `emu`, `pipe`, or `dbg`.

- **Types:** `int` (32-bit), `int*`, `int[]`, `void` (return type only).
- **Declarations:** globals (incl. arrays, constant initializers), functions with
  parameters, locals (incl. arrays).
- **Statements:** `if`/`else`, `while`, `for`, `return`, blocks, expressions.
- **Expressions:** `+ - * / %`, comparisons, `&& || !` (short-circuit), bitwise
  `& | ^ ~`, shifts `<< >>`, unary `-`, assignment, calls, `a[i]`, `*p`, `&x`.
- **Built-ins:** `out(x)` prints an integer; `in()` reads one.
- **Recursion** is supported.

Not supported: structs, floats, `char`/strings, function pointers, `switch`,
`goto`, the preprocessor, multiple source files.

Code generation is stack-machine style and uses the ISA unmodified:

- **Registers** — `R0` holds each expression's result and the return value; `R1`
  is the operator temporary, `R2`/`R3` are scratch, `R6` is the frame pointer, and
  `R7` is a software stack pointer. Temporaries go on the hardware `PUSH`/`POP`
  stack.
- **Calls** — the caller pushes arguments onto the `R7` stack, `CALL`s, then pops
  them; the callee saves and sets the frame pointer, allocates locals, and
  restores it before `RET`. Parameter *i* is at `[R6 + 4 + 4i]`, the saved caller
  FP at `[R6]`, and locals below it. Return addresses stay on the hardware stack.
  `main` is reached from an entry stub (`CALL main; HALT`).
- **Memory** — globals are `.word` data after the code, addressed by label; array
  and pointer accesses compute `base + index*4` and use word `LOAD`/`STORE`.
- **Peephole** — store-to-load forwarding, adjacent `PUSH`/`POP` → `MOV`, and
  no-op `MOV` removal.

Tests cover the lexer and parser (valid programs, error cases, precedence,
associativity), end-to-end runs of the example programs, and a differential test
that compiles each example with both the host C compiler and `mcc` and requires
identical output.

---

## Microarchitecture simulator

`pipe` uses a decoupled functional + timing design. A reference CPU executes the
program, so architectural results are correct by construction; the instruction
stream (with real branch outcomes and memory addresses) then drives a structural
timing model. Instructions are generated on demand into a bounded ring buffer, so
simulator memory is independent of program length — a 20M-instruction run uses
~1.3 MB.

- **Pipeline** — five stages (IF/ID/EX/MEM/WB) advanced one cycle at a time with
  explicit stage latches. A hazard-detection unit inspects the EX/MEM latches; a
  forwarding toggle switches between full EX/MEM forwarding (only load-use stalls
  remain) and none (a consumer waits until its producer reaches WB). IN reads the
  console in MEM, so it counts as a load. Flags are modeled as a 9th register so
  flag-setter → conditional-branch dependencies count. Redirecting fetch costs 2
  cycles after a branch, JMP or CALL, which resolve in EX, and 3 after a RET,
  whose target is read from the stack in MEM.
- **Branch prediction** — static-not-taken, 1-bit, 2-bit bimodal, gshare
  (global-history XOR PC), a 2-way tournament whose chooser selects between
  bimodal and gshare per context, and a 3-way tournament that adds static as a
  fallback; plus a BTB for targets. Mispredictions drive the flush penalty.
- **Caches** — configurable L1 I/D plus a unified L2 (size, block, associativity,
  LRU/FIFO/random replacement); an L1 miss probes L2, an L2 miss goes to memory.
  Misses stall the relevant stage and feed a multi-level AMAT.
- **Superscalar issue** — an in-order N-wide issue model (width 1 reproduces the
  scalar pipeline exactly) reporting IPC scaling and its recurrence-bound limit.
- **Out-of-order** — a Tomasulo-style model: in-order dispatch/commit, OoO
  execute, implicit register renaming (true deps only), a finite ROB, and
  multi-cycle FU latencies (DIV 20, MUL 3, load 2). An `in_order` toggle gives an
  identical-resource baseline to isolate the gain from dynamic scheduling.

### Methodology & validation
- **Oracle equality** — the simulator's final register and memory state is
  asserted equal to an independent `cpu.c` run on every benchmark.
- **Analytical cross-check** — pipeline cycle counts are locked against a
  hand-derived model (this caught a retirement off-by-one during development).
- **RTL cross-check** — the Verilog pipeline takes exactly the cycles the model
  predicts, with and without forwarding, with each branch predictor and with L1
  caches, on every example and on every random program that does not end on a
  bad fetch (see [Verilog cores](#verilog-cores)).
- **37 timing assertions** across pipeline, predictor, cache, and tournament tests.

---

## Results

Measured on the bundled benchmark suite via `tools/run_suite.sh`. Regenerate the
data and charts with `make && sh tools/run_suite.sh && python3 tools/plot.py`.

### Throughput (functional emulator)
~**67 MIPS** — 20,000,063 instructions in 0.30 s.

### Forwarding
Forwarding yields **1.34×–1.71×** by removing data-hazard stalls. The remaining
stalls are load-use hazards, which forwarding cannot eliminate.

| Program | CPI no-fwd | CPI fwd | Speedup |
|---|--:|--:|--:|
| fibonacci | 2.09 | 1.33 | 1.57× |
| bubble_sort | 2.08 | 1.38 | 1.50× |
| nested_loops | 1.71 | 1.05 | 1.63× |
| streaming | 1.93 | 1.13 | 1.71× |

### Branch prediction
![branch prediction accuracy](docs/predictors_accuracy.svg)

The ordering depends on the workload:

- **Correlated branches** (`nested_loops`, a short fixed inner loop): gshare
  learns the repeating `T,T,T,N` pattern and reaches **99.4%**, vs. 79.8% for
  bimodal and 20% for static. It predicts the loop exits, which a per-PC counter
  cannot.
- **Predictable loops** (`streaming`): every dynamic predictor reaches ~99.5%.
- **Tiny / data-dependent code** (`gcd`, `recursive`): dynamic predictors lose to
  static-not-taken. There are too few branches to warm up, and a {bimodal, gshare}
  tournament cannot recover when both components mispredict.
- **Tournament** is never worse than its worse component and tracks the better one
  (nested_loops 99.2% ≈ gshare; bubble_sort matches bimodal).

The 2-way tournament cannot recover the `gcd`/`recursive` cases, since both its
components lose to static there. A 3-way tournament adds static as the warmup
default and lets the dynamic predictors take over once they out-score it
(mispredicts, lower is better):

| Benchmark | static-NT | 2-way tournament | 3-way (+static) |
|---|--:|--:|--:|
| recursive | 1 | 2 | **1** |
| gcd | 2 | 4 | **3** |
| nested_loops | 399 | 4 | 5 |
| bubble_sort | 19 | 9 | 13 |

The 3-way variant recovers `recursive` and improves `gcd`, but the chooser's own
warmup costs one misprediction per branch site, which shows up as a small
regression on loop-heavy code. Adaptation cannot help workloads too short to
amortize training; static wins there because it needs none.

### Caches — the capacity cliff
![L1-D miss rate vs cache size](docs/cache_cliff.svg)

`streaming` sweeps a 1.6 KB array three times. While L1-D is smaller than the
working set the array re-misses every pass (**12.5%**); once it fits (≥ 2 KB) only
first-pass compulsory misses remain (**3.1%**), and CPI drops 1.30 → 1.16.

With a realistic memory latency (100 cycles), adding a unified 16 KB L2 behind the
1 KB L1 lets the spilled working set hit L2 (10 cycles) instead of memory:

| Config | streaming cycles | CPI |
|---|--:|--:|
| L1 only | 32440 | 3.00 |
| L1 + L2 | 16510 | 1.53 |

L2 catches the array (13% L2 miss rate, all compulsory), cutting memory stalls
20400 → 4470 for a **1.96×** speedup; the resulting L1-D AMAT is 3.9 cycles.

### Superscalar issue width
In-order issue at 1, 2, and 4 instructions per cycle (bimodal-2bit, forwarding
on, cycles):

| Benchmark | width 1 | width 2 | width 4 | 1→2 | 1→4 |
|---|--:|--:|--:|--:|--:|
| fibonacci | 74 | 43 | 42 | 1.72× | 1.76× |
| streaming | 12041 | 8839 | 7237 | 1.36× | 1.66× |
| bubble_sort | 181 | 142 | 127 | 1.27× | 1.43× |
| nested_loops | 1313 | 915 | 914 | 1.44× | 1.44× |

Two-wide issue gives 1.3–1.7×. Going to 4-wide helps `streaming` (independent
address and counter chains) but barely moves `fibonacci` and `nested_loops`,
whose loop-carried recurrences (the `a,b` update and the loop counter) cap the
available ILP regardless of issue width.

### Out-of-order vs in-order
Same model, same resources (width 2, ROB 64, DIV=20/MUL=3/load=2 latencies); the
only difference is in-order vs out-of-order execution.

| Benchmark | in-order CPI | OoO CPI | OoO speedup |
|---|--:|--:|--:|
| ooo | 2.92 | 0.64 | 4.60× |
| streaming | 0.67 | 0.50 | 1.33× |
| bubble_sort | — | — | 1.04× |
| fibonacci / nested_loops | — | — | 1.00× |

`ooo` issues an independent long-latency `DIV` each iteration with unrelated
accumulation behind it; OoO overlaps the divides and runs the independent work
during them, reaching IPC 1.58 against in-order's 0.34. `streaming` reaches IPC
1.99 (near the width-2 limit). Recurrence-bound loops (`fibonacci`,
`nested_loops`) gain nothing — dynamic scheduling cannot create ILP that the
dependency chain does not allow.

---

## Verilog cores

Two implementations of the ISA in Verilog-2005 share one set of ports:
`rtl/cpu_single.v` runs one instruction per clock, and `rtl/cpu_pipe.v` is a
five-stage pipeline (IF/ID/EX/MEM/WB) whose `FORWARD` parameter turns forwarding
on or off, whose `PREDICTOR` parameter picks one of `pipe`'s branch predictors,
and which can have `pipe`'s L1 caches. Memory and I/O sit outside the core
behind ports: `cpu_single` needs memory reads that complete in the same cycle,
and `cpu_pipe` has block-RAM timing, where the address goes out before a clock
edge and the data comes back after it. A console access waits while `con_ready`
is low. After each clock edge a retire port reports the completed instruction,
the RAM word or console value it wrote, and the architectural state;
`cpu_pipe`'s also reports what its fetch predicted the instruction from and
whether its fetch and data access missed in the caches. `sim/tb.v` runs a core
in Icarus Verilog with 64 KB of RAM and a stdin/stdout console, then prints the
same register dump as `emu`.

![the five-stage pipeline](docs/pipeline.svg)

The pipeline stalls and drops instructions where `pipe`'s timing model does, so
it takes exactly the cycles `pipe --predictor P` reports for its predictor P
(`--no-forward` when forwarding is off, and the cache flags below when it has
caches). Fetch goes to PC+4 or where the predictor sends it; a branch, JMP or
CALL is resolved in EX and a RET in MEM, and when fetch went the wrong way the
instructions fetched behind it are dropped. SP is kept in EX, so stack
instructions never wait for each other. Halts and faults are detected in EX and
take effect in WB, so the instructions behind them change nothing. Loads and RET
send their address from EX and get the data in MEM; stores write from EX. The
three instructions after a store do not see it if it changes them.

`PREDICTOR` is 0 for none, then 1 to 6 for `pipe`'s `static`, `1bit`, `2bit`,
`gshare`, `tournament` and `tournament3`; `GHIST_BITS` (1 to 10, default 8) is
the global history length, as `pipe --ghist-bits` sets it. JZ, JNZ, JG and JL
are predicted by the chosen predictor, JMP, CALL and RET are predicted taken,
and a 1024-entry BTB gives the target. The tables are 1024-entry block RAMs
(`rtl/pred_table.v`) indexed by PC bits 11–2, gshare's XORed with the history;
the BTB's tags are PC bits 15–12. `pipe` updates its predictor at fetch with
each instruction's real outcome. The pipeline writes the tables when a branch
resolves in EX, so fetch also counts the conditional branches still in ID and
EX at their predicted direction, and a mispredict restores the history. As in
`pipe`, an instruction predicted taken that has no BTB entry costs the full
penalty even when it falls through. The tables clear one entry a cycle while
reset is high, so reset has to last 1024 cycles.

`ICACHE_SIZE`, `ICACHE_ASSOC` and `ICACHE_BLOCK` give an I-cache as
`pipe --l1i SIZE:ASSOC:BLOCK` does, the `DCACHE_` ones a D-cache as `--l1d`
does, `CACHE_FIFO` picks FIFO replacement instead of LRU (`--repl`), and
`MISS_PENALTY` is `--miss-penalty`. Both caches are off by default. They are
`pipe`'s caches (`rtl/cache_tags.v`): they keep tags and replacement order but
no data, so instructions and data still come from memory. An instruction that
misses in the I-cache waits in IF for `MISS_PENALTY` cycles in which the
pipeline does not stall, then fills its line as it leaves IF; one that hits
makes its line the newest from EX. Instructions fetched behind a mispredicted
branch therefore never change the I-cache. Every LOAD, STORE, PUSH, POP, CALL
and RET looks up the D-cache as it leaves EX, device addresses and faulting
accesses included as in `pipe`, and a miss holds the pipeline in MEM for
`MISS_PENALTY` cycles. Sizes must be powers of two, blocks at least 4 bytes, and
the penalty at least 2.

![what has to match between the C models and the Verilog](docs/verification.svg)

`make rtl-test` runs every example (assembly and compiled C) and the programs in
`tests/rtl/` on `emu`, the single-cycle core, the pipeline with and without
forwarding, the pipeline with each predictor, and the pipeline with small
caches, and requires byte-identical output. The `tests/rtl/` programs cover shift counts, flag updates, divide by
zero, illegal opcodes, bad addresses, the stack crossing the device addresses,
console input, NUL characters, pipeline hazards, and branches and jumps that
share predictor and BTB entries with code 4 KB away. `make rtl-lint` checks the
RTL with Verilator.

`make rtl-cosim` builds `sim/cosim.cpp` against the single-cycle core and
against the pipeline with and without forwarding for no predictor and each
predictor, plus gshare and the tournaments with 2 bits of history, plus four
pipelines with caches: LRU and FIFO, direct-mapped to 8-way and fully
associative, with miss penalties from 2 to 10. It runs
`cpu.c` and the Verilator build of the core in lockstep: each time the core
retires an instruction it compares registers, PC, SP, flags, memory and console
output, and at the first difference it prints the instruction, the values that
differ and the instructions before it. Every RAM write and every character the
core produces must belong, in order, to an instruction that retired, and a
second run of each program makes every console access wait 0–3 cycles. With a
predictor, the harness also runs `pipe`'s predictor code (`src/bpred.c`) on the
retired instructions: at every branch, JMP, CALL and RET, the history, table
entries and BTB result the core predicted it from must be the same. With
caches, every fetch and every data access must hit or miss as `pipe`'s cache
code (`src/cache.c`) says. It runs
every example, the `tests/rtl/` programs and 500 random programs from
`tools/randprog.py`. These mix every instruction with loops (some only two or
three instructions long), nested calls, deep stacks, console I/O, branches on
flags from arithmetic near the signed limits, runs of branches back to back,
jumps and returns to the next instruction, unreachable instructions right
behind RETs, random bits in unused instruction fields, and faults. Each
pipeline build's cycle counts must also equal `pipe`'s for the same predictor
and caches.
Those runs use no console input, because `pipe` reads none, and leave out
programs that end on a bad fetch, which `pipe` counts as an instruction.
`RANDOM_PROGRAMS` and `RANDOM_SEED` set the count and the first seed; failing
random programs are copied to `build/cosim-fail/`.

The Icarus builds are `build/cpu_single.vvp`, `build/cpu_pipe.vvp`,
`build/cpu_pipe_nofwd.vvp`, `build/cpu_pipe_<predictor>.vvp` and
`build/cpu_pipe_cache.vvp`; the lockstep builds are `build/cosim`,
`build/cosim_pipe`, `build/cosim_pipe_nofwd`, `build/cosim_pipe_<predictor>`,
`build/cosim_pipe_<predictor>_nofwd`, `build/cosim_pipe_<predictor>_ghist2` and
`build/cosim_cache1` to `build/cosim_cache4`, with predictors named as `pipe`
names them. The Makefile sets the cache builds' parameters, and
`tests/rtl_cosim.sh` gives `pipe` and the harness the same settings.

```sh
./build/bin2hex bs.bin > bs.hex              # $readmemh image of all 64 KB
vvp build/cpu_pipe.vvp +hex=bs.hex           # program output, then the register dump
./build/cosim_pipe bs.bin                    # lockstep run: instructions, cycles, how it ended
./build/cosim_pipe_gshare bs.bin --predictor gshare   # also checks every prediction
./build/cosim_cache1 bs.bin --l1i 1024:4:32 --l1d 1024:4:32   # also checks every cache access
python3 tools/randprog.py --seed 7 out       # out/rand_00007.asm and its console input
```

### SoC and FPGA boards

`rtl/soc.v` puts `cpu_pipe`, with the `tournament3` predictor unless its
`PREDICTOR` parameter says otherwise and with no caches, together with 64 KB of
dual-port block RAM (48 KB with `RAM_HOLE`, which leaves out 0x8000–0xBFFF) and
an 8N1 serial port (`rtl/uart_tx.v`, `rtl/uart_rx.v`). After reset, and after
each program, it waits on the serial port for a program, all little-endian: `L`,
the word count (2 bytes), the words (4 bytes each), the console input length (2
bytes) and the console input. It clears the rest of RAM and runs the program:

- OUT and stores to 0xE000 print the number in decimal and a newline; stores to
  0xE004 print the byte, except that a NUL prints nothing, as in `emu`.
- IN and loads from 0xE008 read the next number from the console input the way
  `emu`'s `scanf("%lu")` does, and 0 once it runs out. The SoC keeps the first
  1 KB of console input.
- At the halt it prints `emu`'s register dump and a 0x00 byte, then waits for the
  next program.

`make soc-test` runs `sim/soc_tb.v`, which acts as the host on the serial pins. It
loads every example, every `tests/rtl/` program and 50 random programs
(`SOC_RANDOM_PROGRAMS`, seeds from `RANDOM_SEED`) with their console input, and
requires the bytes before the 0x00 to equal `emu`'s stdout. RAM starts out
filled with nonzero words, and one run loads `tests/soc/zero_ram.asm` right
after `tests/rtl/stack_mmio.asm` to check that each load clears RAM.

`fpga/` has a top level and a pin file for each board, and `make fpga
BOARD=<board>` builds `build/<board>.fs` with Yosys, nextpnr-himbaechel and
gowin_pack. Both boards use their USB serial port at 115200 baud, one button as
reset, and LED0, lit while a program runs. The one-cycle divide limits the
clock, so the PLL divides the 27 MHz oscillator down:

| Board | `BOARD=` | Reset button | Clock | Maximum by nextpnr | Block RAMs | LUTs |
|---|---|---|--:|--:|--:|--:|
| Tang Nano 20K | `tangnano20k` (default) | pin 88 | 6.75 MHz | 8.18 MHz | 38 of 46 | 28% |
| Tang Nano 9K | `tangnano9k` | pin 4 | 3.375 MHz | 4.42 MHz | 26 of 26 | 72% |

![the CPU on the Tang Nano 9K](docs/tangnano9k.svg)

The 9K's block RAM is too small for 64 KB, so its SoC has no RAM at
0x8000–0xBFFF (`RAM_HOLE`), the `static` predictor and 256 bytes of console
input. A fetch, load, store or stack access in the gap halts the program, as one
past 64 KB does. No example or test program uses the gap: code and data sit
below 0x8000, the C compiler's stack starts at 0x8000 and the hardware stack at
0x10000, and both grow down.

`tools/load.py` runs a program on a board: it sends the program and its console
input in the format above over the board's serial port, then prints what comes
back up to the 0x00. It needs only Python 3 on macOS or Linux. `sh
tests/board_test.sh PORT` runs every example, every `tests/rtl/` and
`tests/soc/` program and 50 random programs (`BOARD_RANDOM_PROGRAMS`) through
it, and requires the same output as `emu`. `make board-test BOARD=<board>` runs
the same test without a board: `build/soc_pty_<board>` is the board's top level
in Verilator behind a pseudo-terminal, with `sim/rPLL.v` in place of the PLL.
If a run is cut short, press the reset button before loading the next program.

The 9K build has run on a real Tang Nano 9K, where `tests/board_test.sh` matched
`emu` on all 28 named programs and on 250 random ones (seeds 1–250). Separate
programs confirmed there that loads, stores, fetches and stack accesses in the
gap halt, and that the words on either side of it work. The reset button and
LED0 haven't been checked. The 20K build hasn't run on a real board, so its PLL
settings and pins are unconfirmed.

```sh
vvp build/soc.vvp +hex=bs.hex                # bs.bin loaded over the serial port, then run
make fpga BOARD=tangnano9k                   # build/tangnano9k.fs
openFPGALoader -b tangnano9k build/tangnano9k.fs   # load it into the FPGA until power-off
python3 tools/load.py PORT bs.bin            # PORT: the board's serial port, e.g. /dev/cu.usbserial-*
sh tests/board_test.sh PORT                  # every example on the board vs. emu
```

---

## Project layout

```
include/   isa.h cpu.h memory.h device.h assembler.h bpred.h cache.h pipe_sim.h
           compiler.h
src/       cpu.c memory.c isa.c device.c        # emulator core + MMIO devices
           lexer.c parser.c encoder.c          # assembler (two-pass)
           clexer.c cparser.c cgen.c           # C compiler (lexer, parser, codegen)
           bpred.c cache.c pipe_sim.c          # microarchitecture model
           main_emu.c main_asm.c disasm.c main_pipe.c main_dbg.c main_cc.c
           bin2hex.c
rtl/       isa.vh alu.v regfile.v              # ISA constants, ALU, register file
           pred_table.v cache_tags.v           # branch predictor table, cache tags
           cpu_single.v cpu_pipe.v             # single-cycle and pipelined cores
           uart_tx.v uart_rx.v soc.v           # serial port, SoC
sim/       tb.v soc_tb.v cosim.cpp             # Icarus testbenches, Verilator lockstep harness
           soc_pty.cpp rPLL.v                  # a board behind a pseudo-terminal
fpga/      tangnano20k.v tangnano20k.cst       # Tang Nano 20K top level and pins
           tangnano9k.v tangnano9k.cst         # Tang Nano 9K top level and pins
examples/  factorial fibonacci bubble_sort nested_loops gcd recursive
           streaming ooo mmio                  # .asm
           straight factorial control funcs fib pointers arrays   # .c
tests/     test_cpu_core test_assembler test_integration test_pipe test_compiler
           roundtrip.sh dbg_test.sh cc_test.sh cc_difftest.sh
           rtl_test.sh rtl_cosim.sh rtl/       # Verilog core tests and edge-case programs
           soc_test.sh soc/                    # SoC test and its RAM-clear program
           board_test.sh                       # every example on a board vs. emu
tools/     run_suite.sh (CSV sweeps)  plot.py (SVG charts)
           randprog.py (random programs for rtl-cosim)
           load.py (runs a program on a board over its serial port)
```
