# How many batches does a four-worker R map need?

At `d529f82e83`, `mtlapply()` divides its input into up to four
contiguous batches per worker. I compared this with one and two
batches per worker. Only the multiplier in
[threads.R](../../../../src/library/base/R/threads.R) changed.
All three builds used the same `libR.so`. Both controls also passed
`live-map.R`, `lapply-compat.R` and `map.R`.

## Median elapsed time in milliseconds

| Workload | Stock `lapply` | Serial `mtlapply` | 4 batches | 8 batches | 16 batches |
| --- | ---: | ---: | ---: | ---: | ---: |
| 40 maps of 200 increments | 3 | 4 | 6 | 9 | 15 |
| Equal work in all 192 elements | 51 | 52 | 13 | 13.5 | 14 |
| All work in the first 48 elements | 51 | 57 | 49 | 26 | 14 |
| Work in every fourth element | 51 | 52.5 | 14 | 14 | 15 |

The last three rows each perform 3,145,728 additions. Moving the
48 busy elements from the start to every fourth position cut the
four-batch time from 49 to 14 ms. With 16 batches, all four workers
can share the busy prefix. Reducing the batch count saved 9 ms on
the tiny maps but still took twice as long as stock. These results
support keeping the current split for uneven inputs.

Each column includes 14 observations per workload in two fresh
processes, one run in each direction across the table. Each process
warmed up once per workload. The [driver](measure.R) checked the
answers and pool state outside the timed region. The loop functions
were compiled with `compiler::cmpfun()` and JIT was off. Elapsed and
CPU times in [samples.csv](samples.csv) use `proc.time()` with
millisecond resolution.

## Reproduction

Use the [same machine and build options](../2026-12-17-d7bfd60af1/README.md)
with stock R `e85781e32c` and the branch at `d529f82e83`. For each
control, copy the branch build and the base sources into a temporary
directory. In the copied `src/library/base/R/threads.R`, replace
`4 * width` with `1 * width` or `2 * width` in the batch size.
Set `R_HOME_DIR` in the copied `bin/R` launcher to the copy's absolute
build path. Run `make -C "$copy/src/library/base" srcdir="$base_source" Rlazycomp`
with `base_source` pointing to the modified base source directory.

From this directory, set `stock`, `build`, `one` and `two` to the
corresponding build directories. Write the measurements to a fresh
file.

```sh
set -e
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
process=0
for kind in stock serial 1 2 4 4 2 1 serial stock; do
    case "$kind" in
        stock) root=$stock ;;
        serial|4) root=$build ;;
        1) root=$one ;;
        2) root=$two ;;
    esac
    process=$((process + 1))
    "$root/bin/R" --vanilla -s -f measure.R --args "$kind" "$process" rerun.csv
done
```
