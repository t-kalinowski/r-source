#!/bin/bash
set -euo pipefail
export ASAN_OPTIONS=detect_leaks=0:halt_on_error=1
export TSAN_OPTIONS=halt_on_error=1:history_size=7
label=$1
cd "$SRC"
git diff --quiet "$(cat "$W/final-rev")" -- src
for variant in build asan tsan; do
    cmd=()
    if test "$variant" != build; then cmd=(setarch x86_64 -R); fi
    log="$W/logs/$label-graph-$variant"
    bin="$W/refined-$variant/bin/Rscript"
    if test "$variant" = build; then bin="$B/bin/Rscript"; fi
    timeout 90 "${cmd[@]}" "$bin" --vanilla tests/native-thread/evidence/runtime-redesign/waits.R > "$log" 2>&1
    tail -n 2 "$log"
done
