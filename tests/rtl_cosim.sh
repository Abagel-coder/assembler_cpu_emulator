#!/bin/sh
# Run every example, every tests/rtl program and $RANDOM_PROGRAMS random programs
# (default 500, seeds from $RANDOM_SEED, default 1) through the lockstep harness
# built for each core: build/cosim (single-cycle), build/cosim_pipe and
# build/cosim_pipe_nofwd (the pipeline with and without forwarding),
# build/cosim_pipe_<predictor>[_nofwd] for each of pipe's branch predictors, and
# build/cosim_pipe_<predictor>_ghist2 with 2 bits of global history for gshare
# and the tournaments, and build/cosim_cache1-4 with the caches cache_flags
# lists. The predictor builds also check every prediction against pipe's
# predictor code, and the cache builds every cache access against pipe's cache
# code. Each build also runs with --wait, so that console accesses wait before
# the device takes them. Each pipeline build's cycle counts must equal pipe
# --csv --predictor <predictor> (none for the first two), with --no-forward for
# the _nofwd builds, --ghist-bits 2 for the _ghist2 ones, and cache_flags for
# the cache builds.
# pipe reads no console input, so the counts come from runs without input.
# Programs that end on a bad fetch are not compared: pipe counts the failed
# fetch as an instruction.
# Failing random programs are copied to build/cosim-fail/.
B=build
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
N=${RANDOM_PROGRAMS:-500}
SEED=${RANDOM_SEED:-1}
fails=0 compared=0 skipped=0
PREDICTORS="none static 1bit 2bit gshare tournament tournament3"
HIST2="gshare tournament tournament3"
PIPES=""
for p in $PREDICTORS; do
    [ $p = none ] && h=cosim_pipe || h=cosim_pipe_$p
    PIPES="$PIPES $h ${h}_nofwd"
done
for p in $HIST2; do PIPES="$PIPES cosim_pipe_${p}_ghist2"; done
CACHES="cosim_cache1 cosim_cache2 cosim_cache3 cosim_cache4"
PIPES="$PIPES $CACHES"

fail() {   # $1 = label, $2 = report; shows the report for the first three failures
    echo "cosim FAIL: $1"
    fails=$((fails + 1))
    [ "$fails" -le 3 ] && [ -s "$2" ] && sed 's/^/    /' "$2"
    return 1
}

field() {  # $1 = 1 (instructions), 2 (cycles) or 3 (ending); $2 = harness summary
    sed -n "s/^\([0-9]*\) instructions, \([0-9]*\) cycles, \(.*\)\$/\\$1/p" "$2"
}

cache_flags() {   # $1 = cache build; the pipe flags it matches (see the Makefile)
    case $1 in
        cosim_cache1) echo "--predictor none --l1i 1024:4:32 --l1d 1024:4:32 --repl lru --miss-penalty 10" ;;
        cosim_cache2) echo "--predictor 2bit --no-forward --l1i 256:2:16 --l1d 128:2:8 --repl fifo --miss-penalty 2" ;;
        cosim_cache3) echo "--predictor tournament3 --l1i 128:4:8 --l1d 256:8:16 --repl lru --miss-penalty 3" ;;
        cosim_cache4) echo "--predictor gshare --l1i 64:1:8 --l1d 64:4:16 --repl fifo --miss-penalty 5" ;;
    esac
}

bp_flag() {   # $1 = harness; the predictor and cache flags for a pipeline build
    case $1 in
        cosim) ;;
        cosim_cache*) cache_flags $1 | sed 's/--no-forward//; s/--miss-penalty [0-9]*//' ;;
        cosim_pipe|cosim_pipe_nofwd) echo "--predictor none" ;;
        *_ghist2) bp=${1#cosim_pipe_}; echo "--predictor ${bp%_ghist2} --ghist-bits 2" ;;
        *) bp=${1#cosim_pipe_}; echo "--predictor ${bp%_nofwd}" ;;
    esac
}

pipe_cycles() {   # $@ = pipe flags; program in $T/p.bin
    $B/pipe --csv "$@" "$T/p.bin" < /dev/null 2> /dev/null | cut -d, -f13
}

check() {  # $1 = label, $2 = console input; program in $T/p.bin. Sets $summary.
    for h in cosim $PIPES; do
        $B/$h "$T/p.bin" "$2" $(bp_flag $h) > "$T/$h.out" 2> /dev/null ||
            { fail "$1 ($h)" "$T/$h.out"; return 1; }
        $B/$h "$T/p.bin" "$2" $(bp_flag $h) --wait 1 > "$T/wait.out" 2> /dev/null ||
            { fail "$1 ($h, console waits)" "$T/wait.out"; return 1; }
    done
    summary="$(field 1 "$T/cosim.out") instructions, $(field 3 "$T/cosim.out")"
    if [ -s "$2" ]; then
        for h in $PIPES; do
            $B/$h "$T/p.bin" /dev/null $(bp_flag $h) > "$T/$h.out" 2> /dev/null ||
                { fail "$1 ($h, no input)" "$T/$h.out"; return 1; }
        done
    fi
    if [ "$(field 3 "$T/cosim_pipe.out")" = "bad fetch address" ]; then
        skipped=$((skipped + 1))
        return 0
    fi
    : > "$T/cycles"
    counts=""
    for p in $PREDICTORS; do
        [ $p = none ] && h=cosim_pipe || h=cosim_pipe_$p
        rtl="$(field 2 "$T/$h.out")/$(field 2 "$T/${h}_nofwd.out")"
        ref="$(pipe_cycles --predictor $p)/$(pipe_cycles --predictor $p --no-forward)"
        [ "$rtl" = "$ref" ] ||
            echo "$p, with/without forwarding: pipeline $rtl cycles, pipe $ref" >> "$T/cycles"
        counts="$counts $p $rtl"
    done
    counts="$counts; 2 history bits:"
    for p in $HIST2; do
        rtl="$(field 2 "$T/cosim_pipe_${p}_ghist2.out")"
        ref="$(pipe_cycles --predictor $p --ghist-bits 2)"
        [ "$rtl" = "$ref" ] || echo "$p, 2 history bits: pipeline $rtl cycles, pipe $ref" >> "$T/cycles"
        counts="$counts $p $rtl"
    done
    counts="$counts; caches:"
    for h in $CACHES; do
        rtl="$(field 2 "$T/$h.out")"
        ref="$(pipe_cycles $(cache_flags $h))"
        [ "$rtl" = "$ref" ] || echo "$h ($(cache_flags $h)): pipeline $rtl cycles, pipe $ref" >> "$T/cycles"
        counts="$counts $rtl"
    done
    if [ -s "$T/cycles" ]; then
        fail "$1 (cycles)" "$T/cycles"
        return 1
    fi
    compared=$((compared + 1))
    summary="$summary; cycles$counts"
}

for f in examples/*.asm tests/rtl/*.asm; do
    in=${f%.asm}.in
    [ -f "$in" ] || in=/dev/null
    if $B/asm "$f" -o "$T/p.bin"; then
        check "$f" "$in" && echo "cosim OK: $f ($summary)"
    else
        fail "$f (assembly)" /dev/null
    fi
done

for f in examples/*.c; do
    if $B/mcc "$f" -o "$T/p.asm" && $B/asm "$T/p.asm" -o "$T/p.bin"; then
        check "$f" /dev/null && echo "cosim OK: $f ($summary)"
    else
        fail "$f (compile)" /dev/null
    fi
done

if [ "$N" -gt 0 ]; then
    python3 tools/randprog.py --seed "$SEED" --count "$N" "$T/rand" || exit 1
    : > "$T/endings"
    for f in "$T"/rand/*.asm; do
        name=random/$(basename "$f" .asm)
        if ! $B/asm "$f" -o "$T/p.bin"; then
            fail "$name (assembly)" /dev/null
        elif check "$name" "${f%.asm}.in"; then
            field 3 "$T/cosim.out" >> "$T/endings"
            continue
        fi
        mkdir -p $B/cosim-fail && cp "$f" "${f%.asm}.in" $B/cosim-fail/
    done
    echo "cosim: $(wc -l < "$T/endings" | tr -d ' ') of $N random programs match on every build" \
         "(seeds $SEED-$((SEED + N - 1))), ending in:"
    sort "$T/endings" | uniq -c
fi

echo "cosim: pipeline cycles equal pipe's on every build for $compared programs;" \
     "$skipped that end on a bad fetch not compared"
[ "$fails" -eq 0 ]
