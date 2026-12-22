#!/bin/bash
# Pass the path to Rscript from the build with publish.patch applied.
set -euo pipefail
test "$#" -eq 1
script=$(dirname "$0")/publish.R
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 TZ=UTC
echo "block,width,mode,sample,elapsed_ms,updates,joint,young,session_requests"
for block in 1 2 3 4 5 6; do
    widths=(1 2 3 4 5)
    modes=(open close)
    if (( block % 2 == 0 )); then
        widths=(5 4 3 2 1)
        modes=(close open)
    fi
    for width in "${widths[@]}"; do
        for mode in "${modes[@]}"; do
            unset R_STUDY_CLOSE_ON_PUBLISH
            if [[ "$mode" == close ]]; then export R_STUDY_CLOSE_ON_PUBLISH=1; fi
            taskset -c 0-5 "$1" --vanilla "$script" "$width" |
                sed "1d; s/^/$block,$width,$mode,/"
        done
    done
done
