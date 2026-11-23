#!/bin/sh
# Load every example, every tests/rtl program and $SOC_RANDOM_PROGRAMS random
# programs (default 50, seeds from $RANDOM_SEED, default 1), with their console
# input, into the SoC (sim/soc_tb.v under Icarus) over its serial port; what
# the SoC sends back must match emu's stdout byte for byte. A last run loads
# tests/soc/zero_ram.asm right after tests/rtl/stack_mmio.asm, which fills the
# stack area, to check that each load clears RAM.
B=build
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
N=${SOC_RANDOM_PROGRAMS:-50}
SEED=${RANDOM_SEED:-1}

command -v vvp > /dev/null || { echo "soc FAIL: vvp not found (install Icarus Verilog)"; exit 1; }

fails=0

compare() {   # $1 = label, $2 = 1 to report a match; expected $T/emu.out, actual $T/soc.out
    if cmp -s "$T/emu.out" "$T/soc.out"; then
        [ "$2" = 1 ] && echo "soc OK: $1"
        return 0
    fi
    echo "soc FAIL: $1"; diff "$T/emu.out" "$T/soc.out" | head -20; fails=1
    return 1
}

check() {     # $1 = label, $2 = console input, $3 = 1 to report a match; program in $T/p.bin
    $B/bin2hex "$T/p.bin" > "$T/p.hex"
    $B/emu "$T/p.bin" < "$2" > "$T/emu.out" 2> /dev/null
    vvp -n $B/soc.vvp +hex="$T/p.hex" +in="$2" > "$T/soc.out" 2> /dev/null
    compare "$1" "$3"
}

for f in examples/*.asm tests/rtl/*.asm; do
    in=${f%.asm}.in
    [ -f "$in" ] || in=/dev/null
    if $B/asm "$f" -o "$T/p.bin"; then
        check "$f" "$in" 1
    else
        echo "soc FAIL: $f (assembly)"; fails=1
    fi
done

for f in examples/*.c; do
    if $B/mcc "$f" -o "$T/p.asm" && $B/asm "$T/p.asm" -o "$T/p.bin"; then
        check "$f" /dev/null 1
    else
        echo "soc FAIL: $f (compile)"; fails=1
    fi
done

if $B/asm tests/rtl/stack_mmio.asm -o "$T/a.bin" && $B/asm tests/soc/zero_ram.asm -o "$T/b.bin"; then
    $B/bin2hex "$T/a.bin" > "$T/a.hex"
    $B/bin2hex "$T/b.bin" > "$T/b.hex"
    { $B/emu "$T/a.bin" < /dev/null; $B/emu "$T/b.bin" < /dev/null; } > "$T/emu.out" 2> /dev/null
    vvp -n $B/soc.vvp +hex="$T/a.hex" +in=/dev/null +hex2="$T/b.hex" +in2=/dev/null \
        > "$T/soc.out" 2> /dev/null
    compare "tests/soc/zero_ram.asm after tests/rtl/stack_mmio.asm" 1
else
    echo "soc FAIL: tests/soc/zero_ram.asm (assembly)"; fails=1
fi

if [ "$N" -gt 0 ]; then
    python3 tools/randprog.py --seed "$SEED" --count "$N" "$T/rand" || exit 1
    ok=0
    for f in "$T"/rand/*.asm; do
        name=random/$(basename "$f" .asm)
        if ! $B/asm "$f" -o "$T/p.bin"; then
            echo "soc FAIL: $name (assembly)"; fails=1
        elif check "$name" "${f%.asm}.in" 0; then
            ok=$((ok + 1))
        fi
    done
    echo "soc: $ok of $N random programs match (seeds $SEED-$((SEED + N - 1)))"
fi

exit $fails
