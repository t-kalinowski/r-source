#!/usr/bin/env bash
set -euo pipefail
before=$1
after=$2
output=$3
driver=$(dirname "$0")/measure.R
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
process=0
for build in before after after before; do
    process=$((process + 1))
    "${!build}/bin/R" --vanilla -s -f "$driver" --args "$build" "$process" "$output"
done
