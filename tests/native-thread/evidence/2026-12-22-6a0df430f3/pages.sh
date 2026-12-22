#!/bin/bash
# Run with the previous allocator plus counters, then the new build.
set -euo pipefail
test "$#" -eq 2
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 TZ=UTC
script=$(dirname "$0")/pages.R
for block in 1 2 3 4; do
    widths=(1 2 3 4 5)
    modes=(before after)
    if (( block % 2 == 0 )); then
        widths=(5 4 3 2 1)
        modes=(after before)
    fi
    for workload in scalar closure cells temporary; do
        for width in "${widths[@]}"; do
            for mode in "${modes[@]}"; do
                build=$1
                if [[ $mode == after ]]; then build=$2; fi
                taskset -c 0-5 "$build/bin/Rscript" --vanilla "$script" "$width" "$workload" |
                    awk -v b="$block" -v m="$mode" 'NR == 1 {print "block,mode," $0; next} {print b "," m "," $0}'
            done
        done
    done
done | awk 'NR == 1 || !/^block,/'
