#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 ]]; then
    echo "Usage: $0 /path/to/fork/bin/Rscript /path/to/stock/bin/R" >&2
    exit 2
fi
candidate=$(realpath "$1")
stock=$(realpath "$2")
examples=$(dirname "$(realpath "$0")")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
export R_LIBS="$work/library"
mkdir "$R_LIBS"

mirror=https://packagemanager.posit.co/cran/2026-12-16/src/contrib
for archive in rlang_1.3.0.tar.gz matrixStats_1.6.0.tar.gz; do
    curl --fail --silent --show-error --location --remote-name "$mirror/$archive"
done
sha256sum -c <<'SHA256'
459f92e11b8a5a51fa4d13de6906621078bae163ade7d595e1962dd26306f5ff  rlang_1.3.0.tar.gz
0ae1bf2744928db92730238cfb0a093d41762b9db6084992c41cce9c30fc9418  matrixStats_1.6.0.tar.gz
SHA256

# The original per-file checksums no longer describe the patched sources.
for pkg in rlang matrixStats; do
    tar -xzf "${pkg}"_*.tar.gz --exclude="$pkg/MD5"
    patch --directory="$pkg" --strip=1 --ignore-whitespace --fuzz=0 < "$examples/$pkg.patch"
done
"$stock" CMD INSTALL --library="$R_LIBS" rlang matrixStats
"$(dirname "$stock")/Rscript" --vanilla "$examples/check.R" stock "$work/reference.rds"
"$candidate" --vanilla "$examples/check.R" worker "$work/reference.rds"
