#!/bin/bash
# Run from the checkout with the path to the threaded Rscript.
set -euo pipefail
test "$#" -eq 1
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 TZ=UTC
script=$(dirname "$0")/collections.R
for round in 1 2 3; do
    for workload in pi bootstrap allocate both return; do
        for width in 1 2 3 4 5; do
            taskset -c 0-5 "$1" --vanilla "$script" "$width" "$workload" |
                awk -v r="$round" 'NR == 1 {print "round," $0; next} {print r "," $0}'
        done
    done
done | awk 'NR == 1 || !/^round,/'
