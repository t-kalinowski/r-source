#!/bin/bash
set -euo pipefail
runner=$(realpath "$1")
cd "$(dirname "$0")"
export TMPDIR="$PWD" R_PROFILE_USER=/dev/null R_ENVIRON_USER=/dev/null
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
export ASAN_OPTIONS=detect_leaks=1:halt_on_error=1
export LSAN_OPTIONS=exitcode=23:log_threads=1
for name in startup control maps parents park pending; do
    log="$name.log"
    timeout 60 setarch x86_64 -R "$runner" --vanilla "$name.R" > "$log" 2>&1
    grep -q 'Processing thread' "$log"
    if grep -E 'ERROR: |SUMMARY: |DEADLYSIGNAL|LeakSanitizer:' "$log"; then exit 1; fi
    echo "PASS $name"
done
