#!/bin/bash
set -euo pipefail
directory=/tmp/r-runtime-20261227.Wec78avK/final-matrix
declare -a jobs=()
declare -a names=(regular asan tsan none)
declare -a cpus=(0,1 2,3 4,5 10,11)
for i in 0 1 2 3; do
    taskset -c "${cpus[$i]}" bash "$directory/launch.sh" "${names[$i]}" > "$directory/${names[$i]}.log" 2>&1 &
    jobs+=("$!")
done
failed=0
for i in 0 1 2 3; do
    if wait "${jobs[$i]}"; then
        echo "PASS ${names[$i]}"
        tail -5 "$directory/${names[$i]}.log"
    else
        failed=1
        echo "FAIL ${names[$i]}"
        tail -15 "$directory/${names[$i]}.log"
    fi
done
if (( failed )); then exit 1; fi
taskset -c 0,1 bash "$directory/launch.sh" barrier > "$directory/barrier.log" 2>&1
tail -6 "$directory/barrier.log"
echo 'PASS strict barrier'
