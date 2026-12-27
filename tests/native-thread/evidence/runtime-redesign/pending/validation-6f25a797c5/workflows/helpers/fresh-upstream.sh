#!/bin/bash
set -euo pipefail
label=$1
git diff --quiet "$(cat "$W/final-rev")" -- src
make -C "$B/tests" clean > "$W/logs/$label-clean" 2>&1
taskset -c 0-2 make -C "$B" check > "$W/logs/$label-upstream" 2>&1
grep -c 'OK$' "$W/logs/$label-upstream"
tail -4 "$W/logs/$label-upstream"
