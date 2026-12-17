# Direct workers and stock R 4.6.2

Measured on 17 December 2026 with stock `e85781e32c` and candidate
`d7bfd60af1`. Both used GCC 13.3.0, `-g -O2` and the bundled BLAS
and LAPACK on Ubuntu 24.04.5 LTS, Linux 6.8.0-155-generic. The Intel
Core i7-8700K has six physical cores and twelve hardware threads.
Processes could use all twelve. No CPU pinning.

## Environment member lookup

The [lookup comparison](lookup/measure.R) isolates the change to
compiled `e$x` in `568710d8e8`. The control build uses the candidate
with just the C changes from that commit reversed. All three builds
used the same configure and compiler options. The control also passed
[members.R](../../members.R).

| Median time for five million reads (ms) | Stock | Control | Candidate |
| --- | ---: | ---: | ---: |
| Compiled `e$x` | 225 | 227.5 | 175 |
| Compiled `e[["x"]]` | 395.5 | 398 | 421.5 |
| Interpreted `e$x` | 1440.5 | 1472 | 1445 |

Compiled `$` passes an existing symbol to `R_subset3_dflt`. The old
path converted it to a string and looked the symbol up again on each
iteration. Restoring that path brought the median back to within 2%
of stock. The interpreted loop changed little. The compiled `[[` loop
took 6.6% longer than stock on the candidate. That path does not use
`R_subset3_dflt`. These timings do not explain its difference.

Each process warmed up each case once and timed seven repetitions.
JIT was off. The two compiled functions used `compiler::cmpfun()`.
Every run checked the sum. The process order was stock, control,
candidate, candidate, control, stock. The [six CSVs](lookup) retain
all 126 observations.

## Serial and parallel measurements

The [serial results](serial) contain the CSV sections from six fresh
processes and the driver summary. Stock, candidate and candidate with
four idle direct workers ran in that order and then in reverse. Each
process measured five workloads seven times after warmup. All 210
answers matched. The idle pool ran four jobs on distinct workers and
drained the queue before timing began.

The [parallel results](parallel) contain the 345 observations from
the fixed-work comparison. Each process ran one width, with five
samples per workload. Width zero uses stock R. At width one the
candidate runs maps in the session and individual jobs on a worker.
Higher widths use direct workers. The driver checked results and
rejected any isolated worker.

At width four, the median first request took 28 microseconds for
an argument and 11 microseconds for a free variable. The corresponding
batches of 24 jobs made 48 and 3,120 requests. Total request time can
exceed elapsed time because jobs overlap. Peak RSS reached 257,624 KiB
in the 32 MB transfer test. Returning the input adopted zero bytes.
Computing one new vector adopted 32,000,048 bytes. The median time to
park readers for a joint collection was 0.07 ms. With them parked,
the collection took 14.57 ms and the native call took 0.005 ms.

The median free-variable map at width four took 84 ms, compared with
64 ms in the [earlier run](../2026-12-16-c084f8b954/README.md).
Three more [fresh processes](width4) gave medians of 84, 66 and 65 ms.
These repeats are separate from the width comparison. Timings use
`proc.time()` and short intervals can round to zero.

## Reproduction

Create the control source from the repository root, using an empty
directory for `control_src`.

```sh
git archive d7bfd60af1 | tar -xf - -C "$control_src"
git diff 568710d8e8^ 568710d8e8 -- src/main/eval.c src/main/subset.c |
    (cd "$control_src" && git apply -R)
```

Configure each source tree in a separate build directory.

```sh
"$src/configure" --enable-R-shlib --with-x=no --without-recommended-packages \
    --with-readline=no --with-tcltk=no --without-aqua --disable-java
make -j8 R
```

From `tests/native-thread`, set `stock`, `control` and `build` to the
three build directories and `out` to a new results directory.

```sh
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
mkdir -p "$out/lookup"
measure() {
    "$1/bin/Rscript" --vanilla evidence/2026-12-17-d7bfd60af1/lookup/measure.R \
        > "$out/lookup/$2.csv"
}
measure "$stock" baseline-1
measure "$control" control-1
measure "$build" candidate-1
measure "$build" candidate-2
measure "$control" control-2
measure "$stock" baseline-2
python3 run-serial-comparison.py "$stock/bin/Rscript" "$build/bin/Rscript" \
    --idle-workers 4 --output "$out/serial"
python3 run-shared.py "$stock/bin/Rscript" "$build/bin/Rscript" "$out/parallel"
mkdir -p "$out/width4"
for i in 1 2 3; do
    "$build/bin/Rscript" --vanilla shared-benchmark.R 4 > "$out/width4/run-$i.csv"
done
```
