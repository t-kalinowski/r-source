#!/usr/bin/env bash
set -euo pipefail
if [[ $# -ne 3 ]]; then
    echo "Usage: $0 candidate/bin/Rscript pristine/bin/Rscript output-dir" >&2
    exit 2
fi
candidate=$(realpath "$1")
upstream=$(realpath "$2")
out=$3
dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
mkdir -p "$out"
for width in 0 1 2 4 6 8; do
    runner=$candidate
    if (( width == 0 )); then runner=$upstream; fi
    echo "Benchmarking width $width with $runner"
    "$runner" --vanilla "$dir/parallel-benchmark.R" 500000 "$width" > "$out/runtime-$width.csv"
done
"$upstream" --vanilla "$dir/summarize-parallel.R" "$out"
