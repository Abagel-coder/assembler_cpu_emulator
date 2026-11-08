#!/bin/sh
# Run every example, every tests/rtl program and $RANDOM_PROGRAMS random programs
# (default 500, seeds from $RANDOM_SEED, default 1) through build/cosim, which
# steps emu's core and the Verilated core together and stops at the first
# difference. Failing random programs are copied to build/cosim-fail/.
B=build
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
N=${RANDOM_PROGRAMS:-500}
SEED=${RANDOM_SEED:-1}
fails=0

fail() {   # $1 = label; prints the harness report for the first three failures
    echo "cosim FAIL: $1"
    fails=$((fails + 1))
    [ "$fails" -le 3 ] && [ -s "$T/out" ] && sed 's/^/    /' "$T/out"
    : > "$T/out"
}

cosim() {   # $1 = label, $2 = stdin file; program in $T/p.bin
    $B/cosim "$T/p.bin" "$2" > "$T/out" 2> /dev/null && return 0
    fail "$1"
    return 1
}

: > "$T/out"
for f in examples/*.asm tests/rtl/*.asm; do
    in=${f%.asm}.in
    [ -f "$in" ] || in=/dev/null
    if $B/asm "$f" -o "$T/p.bin"; then
        cosim "$f" "$in" && echo "cosim OK: $f ($(cat "$T/out"))"
    else
        fail "$f (assembly)"
    fi
done

for f in examples/*.c; do
    if $B/mcc "$f" -o "$T/p.asm" && $B/asm "$T/p.asm" -o "$T/p.bin"; then
        cosim "$f" /dev/null && echo "cosim OK: $f ($(cat "$T/out"))"
    else
        fail "$f (compile)"
    fi
done

if [ "$N" -gt 0 ]; then
    python3 tools/randprog.py --seed "$SEED" --count "$N" "$T/rand" || exit 1
    : > "$T/endings"
    for f in "$T"/rand/*.asm; do
        name=random/$(basename "$f" .asm)
        if ! $B/asm "$f" -o "$T/p.bin"; then
            fail "$name (assembly)"
        elif cosim "$name" "${f%.asm}.in"; then
            sed 's/^.*, //' "$T/out" >> "$T/endings"
            continue
        fi
        mkdir -p $B/cosim-fail && cp "$f" "${f%.asm}.in" $B/cosim-fail/
    done
    echo "cosim: $(wc -l < "$T/endings" | tr -d ' ') of $N random programs match" \
         "(seeds $SEED-$((SEED + N - 1))), ending in:"
    sort "$T/endings" | uniq -c
fi

[ "$fails" -eq 0 ]
