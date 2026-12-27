#!/bin/bash
set -euo pipefail
tag=$1
cd "$SRC"
git diff --quiet "$(cat "$W/final-rev")" -- src tests/Makefile.common
log="$W/logs/$tag-gct-all"
test ! -e "$log"
cd "$B/tests"
test -z "$(find . -maxdepth 1 -name '*.Rout-gct*' -print -quit)"
make -j3 --output-sync=target test-Gct > "$log" 2>&1
cat "$log"
test "$(grep -cE 'comparing .+Rout-gct.+ OK$' "$log")" = 9
test "$(find . -maxdepth 1 -name '*.Rout-gct' | wc -l)" = 9
test -z "$(find . -maxdepth 1 -name '*.Rout-gct.fail' -print -quit)"
echo 'All nine upstream test-Gct comparisons passed'
