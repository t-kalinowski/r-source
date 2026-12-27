# Comparing evaluator results

On Linux, stock R 4.6.2 (`e85781e32c`), `a10bc7ef5e` and `5d77c48ae6`
wrote identical uncompressed version 3 RDS files for 1,272 serial cases.
The [serial probe](serial.R) ran 636 cases interpreted and again with
`compiler::cmpfun()`. Each pass included 156 argument lists applied to
four functions, two aliasing cases, one S3 dispatch group, two groups
of 13 loop ranges and seven functions with 0 to 256 formals.
Of the 1,272 cases, 168 produced the expected error for repeated named
arguments. The files include nested results and the classes, messages
and calls of warnings and errors.

The [map probe](maps.R) used `5d77c48ae6` for both `lapply()` and
`mtlapply()`. It exercised four callbacks with ten argument lists in
both modes. All 80 cases matched at width one. At width three, 76
returned identical values and four unused-argument errors gained
`thread_error` as the first class. The [check](check.R) requires the
same messages, calls and remaining classes. The callbacks read the
apply frame without modifying it.

## Reproduction

Run from this directory. Set `stock`, `previous` and `candidate` to the
three build directories in the order above. Use the same UTF-8 locale
and English diagnostics across builds.

```sh
set -eu
export LC_ALL=C.UTF-8 LANGUAGE=C R_ENVIRON_USER=/dev/null R_PROFILE_USER=/dev/null
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
out=$(mktemp -d)
"$stock/bin/Rscript" --vanilla serial.R "$out/stock.rds"
"$previous/bin/Rscript" --vanilla serial.R "$out/previous.rds"
"$candidate/bin/Rscript" --vanilla serial.R "$out/candidate.rds"
cmp "$out/stock.rds" "$out/previous.rds"
cmp "$out/stock.rds" "$out/candidate.rds"
"$candidate/bin/Rscript" --vanilla maps.R "$out/maps.rds"
"$stock/bin/Rscript" --vanilla check.R "$out/maps.rds"
```
