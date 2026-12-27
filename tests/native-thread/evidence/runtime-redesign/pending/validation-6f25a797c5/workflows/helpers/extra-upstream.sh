#!/bin/bash
# Local modules downstream of argument matching, lazy calls and RNG.
set -euo pipefail
label=$1
git diff --quiet "$(cat "$W/final-rev")" -- src
cd "$B/tests"
for name in IsAs Random Primitive Translation Conditions Misc-dev Docs Regexp; do
    echo "Testing $name"
    make "test-$name" > "$W/logs/$label-dev-$name" 2>&1 || {
       tail -12 "$W/logs/$label-dev-$name"
       exit 1
    }
    tail -2 "$W/logs/$label-dev-$name"
done
