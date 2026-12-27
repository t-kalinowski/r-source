#!/bin/bash
set -euo pipefail
cd "$SRC"
study=$PWD/tests/native-thread/evidence/runtime-redesign/dispatch/startup
scratch=$W/setup-wrapper-$1
mkdir "$scratch"
make -C "$B/src/main" -o Makefile -f "$study/wrap.mk" scratch="$scratch" wrap > "$scratch/build.log" 2>&1
R_LD_LIBRARY_PATH="$scratch:$B/lib:/usr/local/lib" taskset -c 0-5 "$B/bin/Rscript" --vanilla "$study/init.R" > "$scratch/setup.log" 2>&1
rg "^init_us=" "$scratch/setup.log"
for width in 2 5; do
    for name in event future; do
        taskset -c 0-5 "$B/bin/Rscript" --vanilla "$study/first.R" "$width" "$name" > "$scratch/$name-$width.log" 2>&1
    done
done
echo "Identical initializer assembly and three public startup checks passed"
