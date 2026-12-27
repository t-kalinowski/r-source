#!/bin/bash
set -euo pipefail
label=$1
git diff --quiet "$(cat "$W/final-rev")" -- src
env -u GLIBC_TUNABLES taskset -c 0-5 python3 tests/native-thread/integration/embed.py "$B/bin/Rscript" --rsession /usr/lib/rstudio/resources/app/bin/rsession --ark /usr/share/positron/resources/app/extensions/positron-r/resources/ark/ark > "$W/logs/$label-embed" 2>&1
cat "$W/logs/$label-embed"
taskset -c 0-5 bash "$W/loopback.sh" "$label"
taskset -c 0-5 bash "$W/guide.sh" "$label"
