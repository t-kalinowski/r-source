#!/bin/bash
# Arguments are the R homes of stock R, the previous fork, the previous
# allocator with counters and the candidate, followed by an output directory.
set -euo pipefail
test "$#" -eq 5
stock=$(realpath "$1")
before=$(realpath "$2")
counted=$(realpath "$3")
after=$(realpath "$4")
mkdir -p "$5"
output=$(realpath "$5")
here=$(realpath "$(dirname "$0")")
root=$(realpath "$here/../../../..")
cd "$root"
unset R_LIBS R_LIBS_SITE R_LIBS_USER R_HOME OMP_THREAD_LIMIT R_DEFAULT_PACKAGES STUDY_COUNTS
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 TZ=UTC
harness=$here/../2026-12-22-atomic-refcount
paired=$here/../2026-12-22-bb17e60372
previous=$here/../2026-12-22-2005a248a3
trials=$output/stock
mkdir "$trials"
for i in 1 2 3 4 5 6; do
    if (( i == 4 )); then
        "$after/bin/Rscript" --vanilla "$paired/compare.R" "$before" "$after" "$output"
        "$after/bin/Rscript" --vanilla "$previous/summary.R" "$output"
    fi
    taskset -c 0-5 "$stock/bin/Rscript" --vanilla "$harness/measure.R" \
        "$root" stock 5 "$trials/$i" "$stock"
done
for i in 1 2 3 4 5 6; do
    cmp "$trials/$i.answers" "$output/reference"
    awk -v i="$i" 'NR == 1 {if (i == 1) print "block," $0; next} {print i "," $0}' "$trials/$i"
done >"$output/stock.csv"
sha256sum "$output/reference"
echo "Returning lists"
bash "$previous/lists.sh" "$before" "$after" >"$output/lists.csv"
echo "Serial and parallel workloads"
taskset -c 0-5 python3 tests/native-thread/run-serial-comparison.py \
    "$stock/bin/Rscript" "$after/bin/Rscript" --idle-workers 4 --output "$output/serial" >"$output/run-serial.log"
taskset -c 0-5 python3 tests/native-thread/run-shared.py \
    "$stock/bin/Rscript" "$after/bin/Rscript" "$output/parallel" >"$output/run-parallel.log"
echo "Page reuse and local collection"
bash "$here/pages.sh" "$counted" "$after" >"$output/pages.csv"
bash "$here/collections.sh" "$after/bin/Rscript" >"$output/collections.csv"
echo "Bootstrap components"
for width in 0 1 2 3 4 5; do
    taskset -c 0-5 "$after/bin/Rscript" --vanilla tests/native-thread/bootstrap-benchmark.R "$width" 7
done | awk 'NR == 1 || !/^"case",/' >"$output/bootstrap.csv"
wc -l "$output"/*.csv "$output"/parallel/*.csv
