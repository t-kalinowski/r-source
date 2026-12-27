#!/bin/bash
set -euo pipefail
rev=$(cat "$W/final-rev")
cd "$SRC"
git diff --quiet "$rev" -- src tests/native-thread/nested-wait.R
export ASAN_OPTIONS=detect_leaks=0:halt_on_error=1
export TSAN_OPTIONS=halt_on_error=1:history_size=7
export UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1
dir="$W/logs/$1-scheduling"
mkdir "$dir"
export TMPDIR="$dir" R_LIBS="$W/exit-study/lib"
for variant in regular asan tsan ubsan gcc14; do
    arch=()
    case $variant in
        regular) build="$B";;
        asan|tsan) build="$W/refined-$variant"; arch=(setarch x86_64 -R);;
        ubsan|gcc14) build="$W/debug/$variant-${rev:0:10}";;
    esac
    for p in "$W/fair-study/resize.R" "$W/fair-study/select.R" "$W/sibling-wave.R" \
             "$W/slot-review/cancel-head.R" "$W/slot-review/multi-head.R" \
             "$W/readiness-audit/redispatch.R" "$W/entry-study/successor.R" \
             "$W/switch-trial/chain.R" "$W/switch-trial/maskscope.R" \
             "$W/resume-cost/stress.R" "$SRC/tests/native-thread/evidence/runtime-redesign/dispatch/process/fork.R" \
             "$W/process-review/strings.R" "$W/process-review/serial.R" \
             "$W/fork-audit/pool-pipe.R"; do
        testfile=$(basename "$p" .R)
        output="$dir/$variant-$testfile.log"
        args=()
        if [[ $testfile == maskscope ]]; then args=("$W/switch-trial/maskscope.so"); fi
        supervisor=()
        if [[ $testfile == fork ]]; then
            supervisor=(python3 -B "$SRC/tests/native-thread/evidence/runtime-redesign/dispatch/process/reap.py")
        fi
        timeout 90 "${supervisor[@]}" "${arch[@]}" "$build/bin/Rscript" --vanilla "$p" "${args[@]}" > "$output" 2>&1
        echo "PASS $variant $testfile"
        tail -1 "$output"
    done
    for case in single startup-one startup-six; do
        cpus=3
        if [[ $case == startup-six ]]; then cpus=0-5; fi
        output="$dir/$variant-$case.log"
        EXPECTED_LIBR="$build/lib/libR.so" timeout 90 taskset -c "$cpus" "${arch[@]}" \
            "$build/bin/Rscript" --vanilla "$W/single-cpu/${case%%-*}.R" > "$output" 2>&1
        echo "PASS $variant $case"
        tail -1 "$output"
    done
    output="$dir/$variant-descriptors.log"
    LC_ALL=C timeout 90 "${arch[@]}" "$build/bin/Rscript" --vanilla --max-connections=1200 \
        "$SRC/tests/native-thread/evidence/runtime-redesign/dispatch/startup/failure.R" > "$output" 2>&1
    echo "PASS $variant descriptors"
    tail -1 "$output"
done
if grep -E 'WARNING: ThreadSanitizer:|AddressSanitizer:DEADLYSIGNAL|ERROR: AddressSanitizer|runtime error:' "$dir"/*.log; then
    exit 1
fi
