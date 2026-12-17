#!/usr/bin/env bash
set -euo pipefail
stock=$1
before=$2
after=$3
output=$4
driver=$(dirname "$0")/measure.R
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
process=0
measure_map() {
    process=$((process + 1))
    "$1/bin/Rscript" --vanilla "$driver" "$2" "$3" "$4" "$process" "$output"
}
measure_map "$stock" stock 1 stock
for mode in direct snapshot; do
    for width in 1 2 4 8; do
        if [[ $mode == snapshot && $width == 1 ]]; then continue; fi
        measure_map "$before" "$mode" "$width" before
        measure_map "$after" "$mode" "$width" after
        measure_map "$after" "$mode" "$width" after
        measure_map "$before" "$mode" "$width" before
    done
done
measure_map "$stock" stock 1 stock
