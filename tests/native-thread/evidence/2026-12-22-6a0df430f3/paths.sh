#!/bin/bash
# Pass the Rscript from a diagnostic build with paths.patch applied.
set -euo pipefail
test "$#" -eq 1
script=$(realpath "$(dirname "$0")/paths.R")
unset R_LIBS R_LIBS_SITE R_LIBS_USER R_HOME
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 TZ=UTC
echo block,mode,width,name,sample,ms,requests,session,local,joint
for block in 1 2 3 4; do
    cases=(clock untimed direct 1 2 3 4 5)
    if (( block % 2 == 0 )); then cases=(5 4 3 2 1 direct untimed clock); fi
    for spec in "${cases[@]}"; do
        case "$spec" in
            [1-5]) mode=map; width=$spec ;;
            *) mode=$spec; width=1 ;;
        esac
        taskset -c 0-5 "$1" --vanilla "$script" "$mode" "$width" |
            awk -v b="$block" 'NR > 1 {print b "," $0}'
    done
done
