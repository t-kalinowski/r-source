#!/usr/bin/env bash
# Use a new work directory. No system installation of R is needed.
set -euo pipefail
study=$(cd "$(dirname "$0")" && pwd)
if [[ $# != 1 && $# != 3 ]]; then
    echo "Usage: $0 OUTPUT [PREPARED_DIR CANDIDATE.deb]" >&2
    exit 2
fi
if [[ $# == 3 ]]; then
    inputs=$(realpath "$2")
    installer=$(realpath "$3")
fi
mkdir "$1"
cd "$1"

container=(docker run --rm --pull=never --network none --read-only --tmpfs /tmp:exec --ulimit core=0
           --user "$(id -u):$(id -g)" -e HOME=/tmp -e R_LIBS=/work/library
           -v "$PWD:/work" -v "$study:/study:ro" -w /work)
if [[ $# == 1 ]]; then
    inputs=$PWD
    curl -fsSL -o stock.deb https://cdn.posit.co/r/ubuntu-2404/pkgs/r-4.6.2_1_amd64.deb
fi
echo "9cd22ded77ab8097a939ef4d8205f23404657879b30ef6ab8ceaedbb761bc4d7  $inputs/stock.deb" | sha256sum -c
dpkg-deb -x "$inputs/stock.deb" stock
container+=(-v "$PWD/stock/opt/R/4.6.2:/opt/R/4.6.2:ro")
if [[ $# == 1 ]]; then
    python3 "$study/fetch.py" >download.log
    image=$(docker build --quiet - <"$study/Dockerfile")
    echo "$image" >overlay.id
    "${container[@]}" "$image" sh /study/prepare.sh >prepare.log 2>&1
else
    image=$(cat "$inputs/overlay.id")
    sha256sum "$installer" >installer.sha256
    dpkg-deb -x "$installer" release
    prefix=/opt/R/4.6.2-threads
    test -f "release$prefix/bin/Rscript"
    container+=(-v "$PWD/release$prefix:$prefix:ro")
fi

(cd "$inputs" && sha256sum --quiet -c native.sha256)
container+=(-v "$inputs/library:/work/library:ro" -v "$inputs/headers.so:/work/headers.so:ro"
            -v "$inputs/rcpp.so:/work/rcpp.so:ro" "$image")
"${container[@]}" python3 /study/symbols.py | tee symbols.log
"${container[@]}" python3 /study/run.py | tee run.log
"${container[@]}" timeout -k 2 120 /opt/R/4.6.2-threads/bin/Rscript --vanilla /study/recovery.R >recovery.log 2>&1

for runtime in 4.6.2 4.6.2-threads; do
    bindir="/opt/R/$runtime/bin"
    "${container[@]}" env LD_BIND_NOW=1 PATH="$bindir:/usr/local/bin:/usr/bin:/bin" \
        timeout -k 2 120 "$bindir/Rscript" --vanilla /study/registry.R "/work/$runtime.csv"
done
cmp 4.6.2.csv 4.6.2-threads.csv
(cd "$inputs" && sha256sum -c native.sha256) >verified.log
if [[ $# == 1 ]]; then
    diff -u "$study/results.csv" results.csv
else
    for result in logs/*.stock.rds; do
        cmp "$result" "$inputs/$result"
    done
fi
