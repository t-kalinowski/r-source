#!/bin/bash
# Pass R homes for the previous allocator, first shared heap and current build.
set -euo pipefail
test "$#" -eq 3
homes=("$(realpath "$1")" "$(realpath "$2")" "$(realpath "$3")")
labels=(previous shared current)
here=$(realpath "$(dirname "$0")")
cd "$here/../../../.."
unset R_LIBS R_LIBS_SITE R_LIBS_USER R_HOME MALLOC_MMAP_THRESHOLD_ MALLOC_TRIM_THRESHOLD_
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 TZ=UTC
header=1
for round in 1 2 3; do
    for n in 0 12500 16384 20000 25000 32768 50000 65536 100000 131072; do
        history=after
        if (( n == 0 )); then history=first; n=20000; fi
        for offset in 0 1 2; do
            index=$(((round - 1 + offset) % 3))
            taskset -c 0-5 "${homes[$index]}/bin/Rscript" --vanilla "$here/vectors.R" "$history" "$n" |
                awk -v head="$header" -v round="$round" -v build="${labels[$index]}" \
                    'NR == 1 {if (head) print "round,build," $0; next} {print round "," build "," $0}'
            header=0
        done
    done
done
