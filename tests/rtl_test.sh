#!/bin/sh
# Run every example and every tests/rtl program on emu and on the Verilog cores
# under Icarus (sim/tb.v): the single-cycle core, the pipeline with and without
# forwarding, the pipeline with each branch predictor, and the pipeline with
# caches. Each core's stdout must match emu's byte for byte.
# A program reads stdin from tests/rtl/<name>.in when that file exists.
B=build
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

command -v vvp > /dev/null || { echo "rtl FAIL: vvp not found (install Icarus Verilog)"; exit 1; }

fails=0

check() {   # $1 = label, $2 = stdin file; program in $T/p.bin
    $B/bin2hex "$T/p.bin" > "$T/p.hex"
    $B/emu "$T/p.bin" < "$2" > "$T/emu.out" 2> /dev/null
    ok=1
    for core in cpu_single cpu_pipe cpu_pipe_nofwd cpu_pipe_static cpu_pipe_1bit cpu_pipe_2bit \
                cpu_pipe_gshare cpu_pipe_tournament cpu_pipe_tournament3 cpu_pipe_cache; do
        vvp -n $B/$core.vvp +hex="$T/p.hex" < "$2" > "$T/rtl.out" 2> /dev/null
        if ! cmp -s "$T/emu.out" "$T/rtl.out"; then
            echo "rtl FAIL: $1 on $core"; diff "$T/emu.out" "$T/rtl.out"; fails=1; ok=0
        fi
    done
    [ $ok = 1 ] && echo "rtl OK: $1"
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
