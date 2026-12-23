#!/bin/bash
# Alternate the earlier shared build and the candidate on the same cores.
set -euo pipefail
test "$#" -eq 3
before=$(realpath "$1")
after=$(realpath "$2")
mkdir -p "$3"
out=$(realpath "$3")
here=$(realpath "$(dirname "$0")")
unset R_LIBS R_LIBS_SITE R_LIBS_USER R_HOME
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 TZ=UTC
for block in 1 2 3 4 5 6; do
    order=(before after)
    if ((block % 2 == 0)); then order=(after before); fi
    for mode in "${order[@]}"; do
        taskset -c 0-5 "${!mode}/bin/Rscript" --vanilla "$here/../2026-12-23-af6c8ed70b/busy.R" "$block" |
            awk -v mode="$mode" -v b="$block" 'NR == 1 {if (b==1 && mode=="before") print "mode," $0; next} {print mode "," $0}'
    done
done >"$out/readers.csv"
header=1
for block in 1 2 3 4 5 6; do
    order=(before after)
    if ((block % 2 == 0)); then order=(after before); fi
    for width in 1 5; do
        for case in read mixed local sleep; do
            for mode in "${order[@]}"; do
                taskset -c 0-5 "${!mode}/bin/Rscript" --vanilla "$here/writer.R" "$width" "$case" |
                    awk -v mode="$mode" -v b="$block" -v head="$header" \
                        'NR == 1 {if (head) print "mode,block," $0; next} {print mode "," b "," $0}'
                header=0
            done
        done
    done
done >"$out/writers.csv"
