#!/usr/bin/env bash
set -euo pipefail
version=${1:?usage: site.sh VERSION OUTPUT_DIR}
output=${2:?missing output directory}
R_THREADS_VERSION="$version" quarto render doc/native-threads-guide --output-dir _publish
mkdir -p "$output"
cp -R doc/native-threads-guide/_publish/. "$output"
