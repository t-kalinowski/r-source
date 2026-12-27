#!/bin/bash
set -euo pipefail
cd "$SRC"
label=$1
rev=$(cat "$W/final-rev")
git diff --quiet "$rev" -- src
out="$W/build-identity"
objcopy -O binary --only-section=.text "$B/lib/libR.so" "$out/$label.text"
objcopy -O binary --only-section=.text "$B/lib/libRblas.so" "$out/$label.blas"
for reference in STOCK OLD BASE; do
    objcopy -O binary --only-section=.text "${!reference}/lib/libRblas.so" "$out/$label-$reference.blas"
    cmp "$out/$label.blas" "$out/$label-$reference.blas"
done
sha256sum "$out/$label.text" "$out/$label.blas"
readelf -Wl "$B/lib/libR.so" | grep ' TLS '
for path in "$W/logs/$label-build" "$W/logs/$label-asan-build" "$W/logs/$label-tsan-build" "$W/logs/$label-none-build"; do
    grep -Fq 'src/main/threads.c -o threads.o' "$path"
done
bash "$W/final-serial.sh" "$label" > "$W/logs/$label-serial-probes" 2>&1
tail -1 "$W/logs/$label-serial-probes"
"$B/bin/Rscript" --vanilla "$W/verify-map-diff.R" "$W/serial-review/map-$label.rds"
(
    cd tests/native-thread/evidence/runtime-redesign/evaluator/comparison
    stock=$STOCK
    previous=$OLD
    candidate=$B
    export LC_ALL=C.UTF-8 LANGUAGE=C
    out="$W/serial-review/$label"
    mkdir "$out"
    "$stock/bin/Rscript" --vanilla serial.R "$out/stock.rds"
    "$previous/bin/Rscript" --vanilla serial.R "$out/previous.rds"
    "$candidate/bin/Rscript" --vanilla serial.R "$out/candidate.rds"
    cmp "$out/stock.rds" "$out/previous.rds"
    cmp "$out/stock.rds" "$out/candidate.rds"
    "$candidate/bin/Rscript" --vanilla maps.R "$out/maps.rds"
    "$stock/bin/Rscript" --vanilla check.R "$out/maps.rds"
    sha256sum "$out"/*.rds
)
bash "$W/graph-check.sh" "$label"
python3 -B "$W/debug/strict.py" "$rev" > "$W/logs/$label-strict" 2>&1
tail -1 "$W/logs/$label-strict"
if rg -i 'warning:|error:' "$W/debug/strict-${rev:0:10}"; then
    exit 1
fi
echo "Checked the executable, BLAS, serial and concurrent results, pinned waits and strict barrier compilation"
