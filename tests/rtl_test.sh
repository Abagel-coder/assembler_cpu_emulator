#!/bin/sh
# Run every example and every tests/rtl program on emu and on the single-cycle
# Verilog core (sim/tb.v under Icarus); stdout must match byte for byte.
# A program reads stdin from tests/rtl/<name>.in when that file exists.
B=build
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

command -v vvp > /dev/null || { echo "rtl FAIL: vvp not found (install Icarus Verilog)"; exit 1; }

fails=0

check() {   # $1 = label, $2 = stdin file; program in $T/p.bin
    $B/bin2hex "$T/p.bin" > "$T/p.hex"
    $B/emu "$T/p.bin" < "$2" > "$T/emu.out" 2> /dev/null
    vvp -n $B/cpu_single.vvp +hex="$T/p.hex" < "$2" > "$T/rtl.out" 2> /dev/null
    if cmp -s "$T/emu.out" "$T/rtl.out"; then
        echo "rtl OK: $1"
    else
        echo "rtl FAIL: $1"; diff "$T/emu.out" "$T/rtl.out"; fails=1
    fi
}

for f in examples/*.asm tests/rtl/*.asm; do
    in=${f%.asm}.in
    [ -f "$in" ] || in=/dev/null
    if $B/asm "$f" -o "$T/p.bin"; then
        check "$f" "$in"
    else
        echo "rtl FAIL: $f (assembly)"; fails=1
    fi
done

for f in examples/*.c; do
    if $B/mcc "$f" -o "$T/p.asm" && $B/asm "$T/p.asm" -o "$T/p.bin"; then
        check "$f" /dev/null
    else
        echo "rtl FAIL: $f (compile)"; fails=1
    fi
done

exit $fails
