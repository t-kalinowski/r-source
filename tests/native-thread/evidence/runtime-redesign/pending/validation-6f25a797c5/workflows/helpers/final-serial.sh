#!/bin/bash
set -euo pipefail
tag=$1
cd "$W/serial-review"
r=("$B/bin/Rscript" --vanilla)
"${r[@]}" probe.R "$tag.rds"
cmp stock.rds "$tag.rds"
cmp candidate.rds "$tag.rds"
"${r[@]}" map.R "map-$tag.rds"
cmp "map-build.rds" "map-$tag.rds"
"${r[@]}" frames.R > "frames-$tag.log"
"${r[@]}" "$W/counter-help.R"
R_LIBS="$PREV/lib" "${r[@]}" "$W/counters.R"
echo "Serial results, map results and installed documentation passed"
