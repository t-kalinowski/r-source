#!/bin/bash
set -euo pipefail
cd "$SRC"
revision=$(git rev-parse --short=10 "${1:?source revision required}")
out="$W/final-installer/results-$revision"
mkdir "$out"
export R_PROFILE_USER=/dev/null R_ENVIRON_USER=/dev/null
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
python3 -B "$W/final-installer/release.py" "$revision" | tee "$out/release.log"
bash "$W/installed.sh" "$revision" | tee "$out/installed.log"
python3 -B "$W/replay-check.py" "$revision" | tee "$out/replay.log"
CHECK_CPUS=6,7,8 bash "$W/installed-suite.sh" "$revision" | tee "$out/suite.log"
CHECK_CPUS=6,7,8 bash "$W/check-all/check-all-local.sh" "$revision" | tee "$out/check-all.log"
python3 -B "$W/final-installer/audit.py" "$revision" | tee "$out/audit.log"
