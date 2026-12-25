#!/bin/sh
# Run every example, every tests/rtl and tests/soc program and
# $BOARD_RANDOM_PROGRAMS random programs (default 50, seeds from $RANDOM_SEED,
# default 1), with their console input, on the SoC through tools/load.py, and
# require what comes back to equal emu's stdout.
#   sh tests/board_test.sh [PORT]
# PORT is the serial port of a board running the SoC. Without it, the test
# starts $SOC_PTY (default build/soc_pty_tangnano20k), a board in simulation
# behind a pseudo-terminal, and uses that.
B=build
T=$(mktemp -d)
N=${BOARD_RANDOM_PROGRAMS:-50}
SEED=${RANDOM_SEED:-1}
port=$1
pid=
trap '[ -n "$pid" ] && kill $pid 2> /dev/null; rm -rf "$T"' EXIT

if [ -z "$port" ]; then
    ${SOC_PTY:-$B/soc_pty_tangnano20k} > "$T/pty" &
    pid=$!
    i=0
    while [ ! -s "$T/pty" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    port=$(head -n 1 "$T/pty")
    [ -n "$port" ] || { echo "board FAIL: the simulated board did not start"; exit 1; }
fi

fails=0

check() {   # $1 = label, $2 = console input, $3 = 1 to report a match; program in $T/p.bin
    $B/emu "$T/p.bin" < "$2" > "$T/emu.out" 2> /dev/null
    if python3 tools/load.py "$port" "$T/p.bin" "$2" > "$T/board.out" && cmp -s "$T/emu.out" "$T/board.out"; then
        [ "$3" = 1 ] && echo "board OK: $1"
        return 0
    fi
    echo "board FAIL: $1"; diff "$T/emu.out" "$T/board.out" | head -20; fails=1
    return 1
}

for f in examples/*.asm tests/rtl/*.asm tests/soc/*.asm; do
    in=${f%.asm}.in
    [ -f "$in" ] || in=/dev/null
    if $B/asm "$f" -o "$T/p.bin"; then
        check "$f" "$in" 1
    else
        echo "board FAIL: $f (assembly)"; fails=1
    fi
done

for f in examples/*.c; do
    if $B/mcc "$f" -o "$T/p.asm" && $B/asm "$T/p.asm" -o "$T/p.bin"; then
        check "$f" /dev/null 1
    else
        echo "board FAIL: $f (compile)"; fails=1
    fi
done

if [ "$N" -gt 0 ]; then
    python3 tools/randprog.py --seed "$SEED" --count "$N" "$T/rand" || exit 1
    ok=0
    for f in "$T"/rand/*.asm; do
        name=random/$(basename "$f" .asm)
        if ! $B/asm "$f" -o "$T/p.bin"; then
            echo "board FAIL: $name (assembly)"; fails=1
        elif check "$name" "${f%.asm}.in" 0; then
            ok=$((ok + 1))
        fi
    done
    echo "board: $ok of $N random programs match (seeds $SEED-$((SEED + N - 1)))"
fi

exit $fails
