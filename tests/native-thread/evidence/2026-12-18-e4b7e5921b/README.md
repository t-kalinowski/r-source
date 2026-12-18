# Direct workers and stock R 4.6.2

Measured on 18 December 2026 (UTC) with stock `e85781e32c`, the fork
at `e4b7e5921b` and the drivers in that checkout. Both builds used GCC
13.3.0, `-g -O2`, the bundled BLAS and LAPACK and the same configuration.
The host ran Ubuntu 24.04.5 LTS on Linux 6.8.0-155-generic. All twelve
hardware threads of the Intel Core i7-8700K (six physical cores) were
available. Other test builds were paused during measurement.

## Binary interfaces

The two build trees had 42 byte-identical public headers. The
[export comparison](symbols.json) found all 1,256 stock symbols with
their original symbol types. With debug information enabled,
[`abidiff`](abidiff.txt) reported no removed or changed functions
and three additions in `libR`. It found no changes in the bundled
`libRblas` or `libRlapack`.

One exported variable changed size. The internal primitive table
[`R_FunTab`](../../../../src/main/names.c) grew from 30,760 to
31,520 bytes on x86-64. The fork adds 18 thread operations and
`delayedS3Method`. This table is absent from the installed headers.
Code that relies on its length or particular entry offsets can break.

These comparisons use the matched builds below. Configure options
can also change exports. See the [distribution tests](../../compatibility/README.md)
for results with stock package binaries.

At the source root, with the two build paths set, run

```sh
diff -qr "$stock/include" "$build/include"
python3 tests/native-thread/compare-symbols.py "$stock/lib/libR.so" "$build/lib/libR.so"
abidiff --fail-no-debug-info "$stock/lib/libR.so" "$build/lib/libR.so"
```

`abidiff` returned 4 for the reported differences in `libR`.

## Median elapsed time in milliseconds

| Workload | Stock | Width 1 | 2 | 4 | 6 | 8 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Add an argument | 66 | 69 | 53 | 28 | 25 | 23 |
| Read a free variable | 245 | 245 | 233 | 122 | 93 | 102 |
| Allocate and index lists | 70 | 81 | 127 | 70 | 59 | 64 |
| 40 maps of 200 increments | 3 | 3 | 10 | 15 | 32 | 43 |

The table compares stock `lapply()` with `mtlapply()`. Width one runs
the map serially. All other widths use direct workers. For the first
two rows, 24 byte-compiled loops do 131,072 additions apiece. The
second loop looks up a name in its enclosing environment on every
iteration.

[Parallel](parallel) includes all 345 samples, including a version with
24 individual futures. At width four those futures made 48 requests in
the argument case and 3,145,776 in the lexical case. The difference is
one lookup per addition. This counter includes reads that workers
perform themselves while the session waits. The recorded times across
jobs can overlap. RSS and its high water mark cover the whole process.

[Serial](serial) contains 210 observations and the driver summary.
The driver checks results in all three modes. It starts four jobs
together and waits for them to finish before measuring the idle pool.

| Serial workload | Stock | Fork | Four idle workers |
| --- | ---: | ---: | ---: |
| Arithmetic loop | 307.5 | 320.5 | 320 |
| Closures | 263.5 | 271 | 269 |
| Allocation | 202.5 | 204.5 | 205.5 |
| Vector arithmetic | 226.5 | 225 | 226 |
| Environment lookup | 221 | 172 | 172 |

## Reproduce the run

```sh
# Configure each source tree in its own build directory.
"$src/configure" --enable-R-shlib --with-x=no --without-recommended-packages \
    --with-readline=no --with-tcltk=no --without-aqua --disable-java
make -j10 R

# Run from tests/native-thread in the candidate tree.
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
python3 run-serial-comparison.py "$stock/bin/Rscript" "$build/bin/Rscript" \
    --idle-workers 4 --output serial
python3 run-shared.py "$stock/bin/Rscript" "$build/bin/Rscript" parallel
```

The serial driver ran stock, fork and idle in order, then in reverse
order, with seven warmed observations per process. The
[parallel benchmark](../../shared-benchmark.R) ran a fresh process for
each width in ascending order, with five observations per case after
warmup. Samples in the same process share heap and worker state.
Elapsed times from `proc.time()` can round to zero. Results describe
one run order on one machine. Small differences can be noise.
