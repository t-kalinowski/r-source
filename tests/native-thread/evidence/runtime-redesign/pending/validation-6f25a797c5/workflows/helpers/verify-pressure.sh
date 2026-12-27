#!/bin/bash
set -euo pipefail
rev=$(cat "$W/final-rev")
cd "$SRC"
git diff --quiet "$rev" -- src tests/native-thread/lifecycle.R tests/native-thread/live-pressure.R
export ASAN_OPTIONS=detect_leaks=0:halt_on_error=1
export TSAN_OPTIONS=halt_on_error=1:history_size=7
export UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1
dir=$W/logs/$1-pressure
mkdir "$dir"
export TMPDIR="$dir" R_LIBS="$W/exit-study/lib"
run=$W/pressure-checks/run.py
python3 -B "$run" --list | sed 's/^/PASS /' > "$dir/cases.txt"
for variant in regular asan tsan ubsan gcc14; do
    arch=()
    case $variant in
        regular) build="$B";;
        asan|tsan) build="$W/refined-$variant"; arch=(setarch x86_64 -R);;
        ubsan|gcc14) build="$W/debug/$variant-${rev:0:10}";;
    esac
    "${arch[@]}" python3 -B "$run" "$build/bin/Rscript" > "$dir/$variant.log"
    diff -u "$dir/cases.txt" "$dir/$variant.log"
    wc -l "$dir/$variant.log"
done
