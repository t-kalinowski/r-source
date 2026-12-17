#!/usr/bin/env bash
set -euo pipefail
version=${1:?usage: site.sh VERSION OUTPUT_DIR}
output=${2:?missing output directory}
quarto render doc/native-threads-guide --no-clean
mkdir -p "$output"
cp doc/native-threads-guide/_site/index.html "$output/guide.html"
cp doc/native-threads-site/{style.css,home.js,compare.R} "$output"
sed "s/@VERSION@/$version/g" doc/native-threads-site/index.html > "$output/index.html"
