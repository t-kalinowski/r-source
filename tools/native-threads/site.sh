#!/usr/bin/env bash
set -euo pipefail
version=${1:?usage: site.sh VERSION OUTPUT_DIR}
output=${2:?missing output directory}
quarto render doc/native-threads-guide --no-clean
mkdir -p "$output"
cp doc/native-threads-guide/_site/index.html "$output/guide.html"
cp doc/native-threads-site/{style.css,home.js,compare.R} "$output"
cp tests/native-thread/bootstrap-scaling.R "$output"
cp tests/native-thread/evidence/examples/{coordination,publish}.R "$output"
docker run --rm --network none -v "$PWD:/source:ro" -w /source "r-threads:$version" \
    Rscript --vanilla doc/native-threads-site/index.R "$version" > "$output/index.html"
