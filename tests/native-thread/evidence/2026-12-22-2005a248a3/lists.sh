#!/bin/bash
# Run on two builds that differ only by the removal of the result scan.
set -euo pipefail
test "$#" -eq 2
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 TZ=UTC
script=$(dirname "$0")/lists.R
echo "block,width,mode,sample,ms"
for block in 1 2 3 4 5 6; do
    widths=(1 5)
    modes=(before after)
    if (( block % 2 == 0 )); then
        widths=(5 1)
        modes=(after before)
    fi
    for width in "${widths[@]}"; do
        for mode in "${modes[@]}"; do
            build=$1
            if [[ "$mode" == after ]]; then build=$2; fi
            taskset -c 0-5 "$build/bin/Rscript" --vanilla "$script" "$width" |
                sed "s/^/$block,$width,$mode,/"
        done
    done
done
