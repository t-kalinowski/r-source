#!/bin/sh
# Run inside the study container. Only stock R installs or compiles anything.
set -eu
PATH=/opt/R/4.6.2/bin:/usr/local/bin:/usr/bin:/bin
export PATH
mkdir library
R CMD INSTALL --library=/work/library packages/*.tar.gz
Rscript --vanilla - <<'EOF'
lock <- read.csv("/study/packages.csv")
pkgs <- installed.packages(lib.loc = "/work/library")
stopifnot(setequal(lock$package, rownames(pkgs)),
          all(pkgs[lock$package, "Version"] == lock$version),
          all(startsWith(pkgs[, "Built"], "R 4.6.0;")))
write.csv(pkgs[, c("Package", "Version", "Built")], "installed.csv", row.names = FALSE)
EOF
cp /study/headers.cpp /study/rcpp.cpp .
PKG_CPPFLAGS="-DTBB_INTERFACE_NEW -I/work/library/cpp11/include -I/work/library/BH/include \
-I/work/library/StanHeaders/include -I/work/library/RcppEigen/include \
-I/work/library/RcppParallel/include" PKG_LIBS=-ltbb R CMD SHLIB headers.cpp
PKG_CPPFLAGS="-I/work/library/Rcpp/include" R CMD SHLIB rcpp.cpp
find library -name '*.so' | sort | xargs sha256sum > native.sha256
sha256sum headers.so rcpp.so >> native.sha256
