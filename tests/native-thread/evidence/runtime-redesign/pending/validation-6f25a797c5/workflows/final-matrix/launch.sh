#!/bin/bash
set -euo pipefail

SRC=/home/tomasz/.codex/worktrees/dfc4/r-source
W=/tmp/r-runtime-20261227.Wec78avK
PREV=/tmp/mtl-dfc4.2AzYm03L
STOCK=$PREV/stock
BASE=$PREV/baseline
OLD=$PREV/candidate
B=$W/refined
export SRC W PREV STOCK BASE OLD B
export R_ENVIRON_USER=/dev/null R_PROFILE_USER=/dev/null
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 R_LIBS=$W/optional
export LC_ALL=C.UTF-8 LANGUAGE=C
unset R_LD_LIBRARY_PATH LD_LIBRARY_PATH

mode=$1
revision=6f25a797c5e6fcd69f44351b3809af44c0eec1d2
test "$(cat "$W/final-rev")" = "$revision"
cd "$SRC"
git diff --quiet "$revision" -- src configure tests/Makefile.common \
    tests/native-thread/run.sh tests/native-thread/lifecycle.py \
    ':(glob)tests/native-thread/*.R' tests/native-thread/fixtures
mkdir -p "$W/final-matrix/status"
case $mode in
    regular) target=$B; label=refined; arch=();;
    asan) target=$W/refined-asan; label=refined-asan; arch=(setarch x86_64 -R);;
    tsan) target=$W/refined-tsan; label=refined-tsan; arch=(setarch x86_64 -R);;
    none) target=$W/refined-none; label=refined-none; arch=();;
    barrier) target=$W/debug/barrier-${revision:0:10}; label=refined-barrier; arch=();;
    *) exit 2;;
esac
test ! -e "$target"
test ! -e "$W/final-matrix/status/$mode.exit"
runtime_matrix_status() {
    status=$?
    printf '%s\n' "$status" > "$W/final-matrix/status/$mode.exit"
}
trap runtime_matrix_status EXIT
date -u
printf 'Source %s, variant %s\n' "$revision" "$mode"

runtime_matrix_suite() {
    cd "$SRC"
    env --default-signal=INT,QUIT "${arch[@]}" bash tests/native-thread/run.sh \
        "$target/bin/R" "$STOCK/bin/R" "$W/out/$label" > "$W/logs/$label-suite" 2>&1
    test "$(grep -c '^PASS ' "$W/logs/$label-suite")" = 137
    test "$(grep -c '^PASS ' "$W/out/$label/lifecycle.log")" = 20
    tail -5 "$W/logs/$label-suite"
    if rg -n 'ERROR: AddressSanitizer|AddressSanitizer:DEADLYSIGNAL|WARNING: ThreadSanitizer|FATAL: ThreadSanitizer|SUMMARY: ThreadSanitizer|runtime error:' \
        "$W/logs/$label-build" "$W/out/$label"; then
        exit 1
    fi
}

if [[ $mode == barrier ]]; then
    env -u GLIBC_TUNABLES bash "$W/debug/barrier.sh" "$revision" 2
    test "$(grep -c '^PASS ' "$target/cases.log")" = 24
    date -u
    exit 0
fi

mkdir "$target" "$target/tmp"
export TMPDIR=$target/tmp
cd "$target"
options=(--enable-R-shlib --with-x=no --without-recommended-packages \
         --with-readline=no --with-tcltk=no --without-aqua --disable-java)
flags=()
case $mode in
    regular) ;;
    asan|tsan)
        type=address
        if [[ $mode == tsan ]]; then type=thread; fi
        opt="-O1 -g -fno-omit-frame-pointer -fsanitize=$type"
        flags=(CPPFLAGS=-U_FORTIFY_SOURCE CFLAGS="$opt" FFLAGS="$opt" \
               CXXFLAGS="$opt" LDFLAGS=-fsanitize="$type")
        export ASAN_OPTIONS=detect_leaks=0:halt_on_error=1
        export TSAN_OPTIONS=halt_on_error=1:history_size=7
        ;;
    none) export r_cv_header_glibc2=no;;
esac
"${arch[@]}" "$SRC/configure" "${options[@]}" "${flags[@]}" > "$W/logs/$label-configure" 2>&1
if [[ $mode == regular ]]; then
    for control in "$STOCK" "$BASE" "$OLD" "$W/selected" "$W/verified"; do
        diff -u <(./config.status --config) <("$control/config.status" --config)
    done
fi
"${arch[@]}" make -j2 > "$W/logs/$label-build" 2>&1
grep -F 'src/main/threads.c -o threads.o' "$W/logs/$label-build"
date -u

if [[ $mode == none ]]; then
    grep -F '#undef R_NATIVE_THREADS' src/include/config.h
    "$target/bin/Rscript" --vanilla "$W/nonative.R" > "$W/logs/$label-smoke" 2>&1
    tail -1 "$W/logs/$label-smoke"
    exit 0
fi
grep -F '#define R_NATIVE_THREADS 1' src/include/config.h
if [[ $mode == regular ]]; then
    make -j2 -C src/library docs > "$W/logs/$label-docs" 2>&1
    make -C doc NEWS.rds NEWS.2.rds NEWS.3.rds >> "$W/logs/$label-docs" 2>&1
    cd "$SRC"
    python3 -B tests/native-thread/compare-symbols.py "$STOCK/lib/libR.so" "$B/lib/libR.so" > "$W/logs/$label-symbols"
    diff -qr "$STOCK/include" "$B/include" > "$W/logs/$label-headers"
    readelf -Wl "$B/lib/libR.so" | grep ' TLS ' > "$W/logs/$label-tls"
    for library in libR libRblas; do
        suffix=text
        if [[ $library == libRblas ]]; then suffix=blas; fi
        objcopy -O binary --only-section=.text "$B/lib/$library.so" "$W/build-identity/$label.$suffix"
    done
    cat "$W/logs/$label-symbols" "$W/logs/$label-tls"
fi
runtime_matrix_suite
if [[ $mode == regular ]]; then
    for form in direct private child; do
        timeout 15 "$B/bin/Rscript" --vanilla "$W/wait-worker-nested-recur.R" "$form" > "$W/logs/$label-recur-$form" 2>&1
    done
    cmp "$W/logs/$label-recur-direct" "$W/logs/$label-recur-private"
    cmp "$W/logs/$label-recur-direct" "$W/logs/$label-recur-child"
    timeout 90 "$B/bin/Rscript" --vanilla tests/native-thread/evidence/2026-12-23-f0731857c0/contention.R > "$W/logs/$label-contention" 2>&1
    bash "$W/eval-probes.sh" build "$label"
fi
git diff --quiet "$revision" -- src configure tests/Makefile.common \
    tests/native-thread/run.sh tests/native-thread/lifecycle.py \
    ':(glob)tests/native-thread/*.R' tests/native-thread/fixtures
date -u
