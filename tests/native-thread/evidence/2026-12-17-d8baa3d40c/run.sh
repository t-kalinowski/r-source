#!/usr/bin/env bash
set -euo pipefail
stock=$1
before=$2
after=$3
output=$4
driver=$(dirname "$0")/measure.R
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
process=0
measure_apply() {
    process=$((process + 1))
    "$1/bin/R" --vanilla -s -f "$driver" --args "$2" "$3" "$process" "$output"
}
measure_apply "$stock" stock 1
for width in 1 2 4 8; do
    measure_apply "$before" before "$width"
    measure_apply "$after" after "$width"
    measure_apply "$after" after "$width"
    measure_apply "$before" before "$width"
done
measure_apply "$stock" stock 1
