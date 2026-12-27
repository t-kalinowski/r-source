#!/bin/bash
set -euo pipefail
cd "$SRC"
target=$1
label=$2
arch=()
case "$target" in
    build) ;;
    asan) export ASAN_OPTIONS=detect_leaks=0:halt_on_error=1; arch=(setarch x86_64 -R);;
    tsan) export TSAN_OPTIONS=halt_on_error=1:history_size=7; arch=(setarch x86_64 -R);;
    *) exit 2;;
esac
directory="$W/refined-$target"
if [[ $target = build ]]; then directory="$B"; fi
bin="$directory/bin/Rscript"
logs="$W/logs/$label-extra"
mkdir "$logs"
run=(timeout 90 "${arch[@]}" "$bin" --vanilla)
for p in smoke dots; do
    "${run[@]}" "$W/loop-study/$p.R" "$directory/lib" > "$logs/$p" 2>&1
    tail -1 "$logs/$p"
done
"${run[@]}" "$W/named-child.R" > "$logs/named-child" 2>&1
for p in pins cancel; do
    "${run[@]}" "$W/result-audit/$p.R" > "$logs/$p" 2>&1
    tail -1 "$logs/$p"
done
"${run[@]}" tests/native-thread/evidence/runtime-redesign/waits.R > "$logs/fan-in" 2>&1
tail -2 "$logs/fan-in"
"${run[@]}" "$W/wait-resumption-stress.R" > "$logs/regroup" 2>&1
tail -1 "$logs/regroup"
echo "Passed extra checks for $target"
