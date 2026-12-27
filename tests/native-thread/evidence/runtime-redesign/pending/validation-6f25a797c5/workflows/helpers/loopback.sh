#!/bin/bash
set -euo pipefail
label=$1
src=$SRC/tests/native-thread/integration
export R_LIBS="$W/integration/library:$W/optional"
timeout 25 "$B/bin/Rscript" --vanilla "$src/direct-loop.R" > "$W/logs/$label-direct" 2>&1
tail -n 4 "$W/logs/$label-direct"
timeout 45 python3 "$src/loopback.py" "$B/bin/Rscript" > "$W/logs/$label-loopback" 2>&1
tail -n 4 "$W/logs/$label-loopback"
