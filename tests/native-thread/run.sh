#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 2 ]]; then
  echo "Usage: $0 /path/to/candidate/bin/R /path/to/pristine/bin/R [results-dir]" >&2
  exit 2
fi
thread_candidate=$(realpath "$1")
thread_upstream=$(realpath "$2")
thread_tests=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
thread_results=${3:-"$thread_tests/results"}
mkdir -p "$thread_results"
thread_results=$(realpath "$thread_results")
thread_tmp=$(mktemp -d)
trap 'rm -rf -- "$thread_tmp"' EXIT
mkdir -p "$thread_tmp/library"

export R_LIBS="$thread_tmp/library${R_LIBS:+:$R_LIBS}"
thread_rscript="$(dirname -- "$thread_candidate")/Rscript"

env -u GLIBC_TUNABLES timeout 30 "$thread_rscript" --vanilla \
  "$thread_tests/startup.R" > "$thread_results/startup.log" 2>&1
env -u GLIBC_TUNABLES timeout 30 "$thread_candidate" --vanilla --slave \
  -f "$thread_tests/startup.R" >> "$thread_results/startup.log" 2>&1
echo "PASS startup"
timeout 30 "$thread_rscript" --vanilla \
  "$thread_tests/live-pool.R" > "$thread_results/live-pool.log" 2>&1
echo "PASS shared-heap pool"

# Compile once with pristine R. The candidate loads these exact binaries.
for fixture in nativecompat threadpolicy; do
  cp -R "$thread_tests/fixtures/$fixture" "$thread_tmp/$fixture"
  "$thread_upstream" CMD INSTALL --preclean --no-byte-compile \
    --library="$thread_tmp/library" "$thread_tmp/$fixture" \
    > "$thread_results/install-$fixture.log" 2>&1
done

for limit in 30000 90000; do
  timeout 90 "$thread_rscript" --vanilla --max-ppsize="$limit" \
    "$thread_tests/nested-stacks.R" > "$thread_results/nested-stacks-$limit.log" 2>&1
  echo "PASS nested-stacks $limit"
done

# Each mode exercises both evaluators and every width on the same pool.
# Give each independent run its own deadline. Under instrumentation the
# repeated full collections can outlast a single deadline for all four.
for mode in private native host promote; do
  timeout 90 "$thread_rscript" --vanilla "$thread_tests/nested-pool.R" "$mode" \
    > "$thread_results/nested-pool-$mode.log" 2>&1
done
echo "PASS nested-pool"

for test in live-lookup live-ownership live-boundaries live-conditions live-concurrent \
            live-native live-access live-publication live-strings live-roots live-completion \
            live-bytecode live-bytecode-replacement live-generations live-gc live-pressure shared-heap \
            shared-pages live-messages \
            live-dependencies live-wait nested-wait nested-depth nested-conditions \
            live-idle live-host-events live-expressions nested-futures \
            live-map nested-map \
            live-calls live-environments live-bindings live-rebinding live-frames live-eval \
            live-options live-attributes live-matrices live-matching live-formula live-terms \
            live-model-frame live-model-matrix live-cases live-sequences live-sort \
            live-radix live-dataframes live-groups live-time live-random rng-streams live-math live-queries \
            live-lapack live-character live-regex live-handlers live-warnings live-classes \
            live-s3 live-dll live-references live-lazy shared-promises live-stats live-regression \
            live-locale live-format live-sprintf width inline-bindings members thread-core \
            conditions warnings visibility completion scheduler lapply-compat map jit \
            expressions methods s3-lookup stats utils lazy lazy-list shared-payload compact \
            text characters matrices lapack reductions radix grouping tables random \
            random-overflow distributions regression models glm optimization local-scope \
            lookups dots environment-attributes gc-torture nativecompat native-workers legacy-native \
            concurrent-native native-dots legacy-runtime exports threadpolicy policy queued events event-sets event-load scalar-lists \
            times custom-resource-gates; do
  timeout 90 "$thread_rscript" --vanilla "$thread_tests/$test.R" \
    > "$thread_results/$test.log" 2>&1
  echo "PASS $test"
done

python3 "$thread_tests/lifecycle.py" "$thread_rscript" \
  > "$thread_results/lifecycle.log" 2>&1
echo "PASS lifecycle"

# CRAN package checks are optional: provide the same upstream-built package
# library in R_LIBS. No package download or installation is implicit here.
if "$thread_rscript" --vanilla -e \
  'quit(status = !all(vapply(c("digest", "jsonlite", "data.table"), requireNamespace, logical(1), quietly=TRUE)))' \
  > /dev/null 2>&1; then
  timeout 90 "$thread_rscript" --vanilla "$thread_tests/packages.R" \
    > "$thread_results/packages.log" 2>&1
  echo "PASS unchanged CRAN package binaries"
fi

if "$thread_rscript" --vanilla -e \
  'quit(status = !all(vapply(c("xfun", "assertthat", "magrittr", "RColorBrewer"), requireNamespace, logical(1), quietly=TRUE)))' \
  > /dev/null 2>&1; then
  timeout 90 "$thread_rscript" --vanilla "$thread_tests/live-packages.R" \
    > "$thread_results/live-packages.log" 2>&1
  echo "PASS unchanged CRAN package exports in workers"
fi

if "$thread_rscript" --vanilla -e \
  'quit(status = !all(c("Matrix", "MASS", "survival", "rpart", "mgcv", "nlme", "dplyr", "data.table") %in% rownames(installed.packages())))' \
  > /dev/null 2>&1; then
  timeout 90 "$thread_rscript" --vanilla "$thread_tests/library.R" concurrent \
    > "$thread_results/library.log" 2>&1
  echo "PASS existing package library during background evaluation"
fi

echo "Results: $thread_results"
