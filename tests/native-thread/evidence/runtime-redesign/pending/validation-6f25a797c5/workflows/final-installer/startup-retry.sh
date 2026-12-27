#!/bin/bash
set -euo pipefail
cd "$SRC"
revision=$(git rev-parse --short=10 "${1:?source revision required}")
release="$W/release-$revision"
out="$W/final-installer/results-$revision/startup-retry.log"
image=$(cat "$release/runtime.id")
docker run --rm --pull=never --network none --read-only --tmpfs /tmp:exec \
    --ulimit core=0 --ulimit nofile=2048:2048 --cpuset-cpus 6,7,8 \
    -e LC_ALL=C -e R_PROFILE_USER=/dev/null -e R_ENVIRON_USER=/dev/null \
    -e OPENBLAS_NUM_THREADS=1 -e OMP_NUM_THREADS=1 -i "$image" \
    Rscript --vanilla --max-connections=1200 - \
    < "$release/source/tests/native-thread/evidence/runtime-redesign/dispatch/startup/failure.R" \
    > "$out" 2>&1
grep -Fx 'Failed pool starts left no pipes and a later submission succeeded' "$out"
