#!/usr/bin/env bash
set -euo pipefail
stock=$1
before=$2
after=$3
output=$4
driver=$(dirname "$0")/measure.R
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
process=0
for build in stock before after after before stock; do
    process=$((process + 1))
    "${!build}/bin/R" --vanilla -s -f "$driver" --args "$build" "$process" "$output"
done
