#!/usr/bin/env bash
# Run at the repository root. Supply a switch-enabled Rscript and a new directory.
set -eu
rscript=$1
profile=$2
out=$3
here=$(dirname "$0")
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1

case "$profile" in
    full)       cpus=0-5; rounds=6; cases=(read-5 mixed-5 map-2 map-5) ;;
    tail)       cpus=0; rounds=8; cases=(read-1 mixed-1) ;;
    counts)     cpus=0-5; rounds=2; cases=(read-2 mixed-2 map-2 read-5 mixed-5 map-5) ;;
    counts_one) cpus=0; rounds=2; cases=(read-1 mixed-1); profile=counts ;;
    *) exit 1 ;;
esac

mkdir "$out"
n=$((2 * ${#cases[@]}))
for ((round=1; round<=rounds; round++)); do
    for ((j=0; j<n; j++)); do
        # Reverse the entire sequence on even rounds, including the pair order.
        k=$((round % 2 ? j : n - 1 - j))
        mode=$((k % 2))
        entry=${cases[k/2]}
        work=${entry%-*}
        width=${entry#*-}
        stem=$out/$round-$entry-$mode
        if [[ $work == map ]]; then
            args=(tests/native-thread/map-benchmark.R "$width" full write_scalar write_list)
        else
            args=("$here/writer.R" "$width" "$work" "$profile")
            if [[ $profile == tail ]]; then args+=("$stem.delays.csv"); fi
        fi
        WRITER_POLL=$mode taskset -c "$cpus" "$rscript" --vanilla "${args[@]}" \
            > "$stem.csv" 2> "$stem.log"
        grep -qx "WRITER_MODE=$mode" "$stem.log"
        if [[ $profile == counts ]]; then
            grep -q '^WRITER_COUNTERS=' "$stem.log"
        elif grep -q '^WRITER_COUNTERS=' "$stem.log"; then
            echo "Use the build without counters for timings" >&2
            exit 1
        fi
    done
done
