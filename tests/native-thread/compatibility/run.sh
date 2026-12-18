#!/usr/bin/env bash
# Use a new work directory. No system installation of R is needed.
set -euo pipefail
study=$(cd "$(dirname "$0")" && pwd)
mkdir "$1"
cd "$1"

curl -fsSL -o stock.deb https://cdn.posit.co/r/ubuntu-2404/pkgs/r-4.6.2_1_amd64.deb
echo "9cd22ded77ab8097a939ef4d8205f23404657879b30ef6ab8ceaedbb761bc4d7  stock.deb" | sha256sum -c
dpkg-deb -x stock.deb stock
python3 "$study/fetch.py" >download.log

image=$(docker build --quiet - <"$study/Dockerfile")
container=(docker run --rm --network none --read-only --tmpfs /tmp:exec --ulimit core=0
           --user "$(id -u):$(id -g)" -e HOME=/tmp -e R_LIBS=/work/library
           -v "$PWD/stock/opt/R/4.6.2:/opt/R/4.6.2:ro" -v "$PWD:/work"
           -v "$study:/study:ro" -w /work)
"${container[@]}" "$image" sh /study/prepare.sh >prepare.log 2>&1

container+=(-v "$PWD/library:/work/library:ro" "$image")
"${container[@]}" python3 /study/symbols.py | tee symbols.log
"${container[@]}" python3 /study/run.py | tee run.log
"${container[@]}" Rscript --vanilla /study/recovery.R >recovery.log 2>&1
sha256sum -c native.sha256 >verified.log
diff -u "$study/results.csv" results.csv

for runtime in 4.6.2 4.6.2-threads; do
    bindir="/opt/R/$runtime/bin"
    "${container[@]}" env LD_BIND_NOW=1 PATH="$bindir:/usr/local/bin:/usr/bin:/bin" \
        "$bindir/Rscript" --vanilla /study/registry.R "/work/$runtime.csv"
done
cmp 4.6.2.csv 4.6.2-threads.csv
