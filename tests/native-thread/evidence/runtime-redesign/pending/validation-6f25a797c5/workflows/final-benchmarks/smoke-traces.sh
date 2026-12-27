#!/bin/bash
set -euo pipefail
: "${W:?}" "${SRC:?}" "${PREV:?}" "${BASE:?}" "${B:?}"
cd "$SRC"
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
export R_ENVIRON_USER=/dev/null R_PROFILE_USER=/dev/null
study="$W/final-benchmarks"
script="$SRC/tests/native-thread/evidence/runtime-redesign/dispatch/trace.py"
test ! -e "$study/postapply-new"
test ! -e "$study/postapply-old"
taskset -c 0-5 python3 -B "$script" "$B" "$study/postapply-new" --widths 2 5 \
    > "$study/postapply-new.log" 2>&1
taskset -c 0-5 python3 -B "$script" "$BASE" "$study/postapply-old" \
    --baseline-source "$PREV/old" --widths 2 5 > "$study/postapply-old.log" 2>&1
python3 -B "$W/verify-overlap.py" "$study/postapply-new" "$study/postapply-old" \
    > "$study/postapply-overlap.log"
echo "Current and baseline public trace commands passed at widths two and five"
