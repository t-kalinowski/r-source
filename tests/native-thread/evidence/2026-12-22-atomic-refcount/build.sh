#!/bin/bash
# Run from a checkout. Keep generated sources, builds and logs outside it.
set -euo pipefail
study=$(realpath "$(dirname "$0")")
output=$(realpath "$1")
for name in original atomic switch counted; do
    src="$output/$name-src"
    build="$output/$name"
    mkdir "$src" "$build"
    git archive --format=tar cc33ee15e118dbf8e63d70e9a593ddd56db4081f | tar -xf - -C "$src"
    if [[ $name != original ]]; then
        for change in atomic switch counted; do
            patch -F0 -d "$src" -p1 < "$study/$change.patch"
            if [[ $name == "$change" ]]; then break; fi
        done
    fi
    echo "Configuring $name at $(date -u)"
    (cd "$build"; "$src/configure" --enable-R-shlib --with-x=no \
        --without-recommended-packages --with-readline=no --with-tcltk=no \
        --without-aqua --disable-java) > "$output/$name-config.log" 2>&1
    echo "Building $name at $(date -u)"
    make -j9 -C "$build" > "$output/$name-build.log" 2>&1
    "$build/bin/Rscript" --vanilla -e 'print(R.version.string)'
done
cp "$study/read-counts.c" "$output/"
(cd "$output"; original/bin/R CMD SHLIB read-counts.c)
