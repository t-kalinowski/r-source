# Direct workers and stock R 4.6.2

Measured on 16 December 2026 with stock `e85781e32c`, candidate
`c084f8b954` and the drivers at `f66b50f84f`. Both builds used GCC
13.3.0, `-g -O2` and the bundled BLAS and LAPACK. The host ran
Ubuntu 24.04.5 LTS on Linux 6.8.0-155-generic, with an Intel Core
i7-8700K (six physical cores, twelve hardware threads). Processes
could use all twelve hardware threads. No CPU pinning.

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

[Serial](serial) contains the CSV portion of each log and the driver
summary. Each process timed seven repetitions of each workload. The
driver checks every result across all three modes. The idle pool ran
four simultaneous jobs and drained before timing began.

[Parallel](parallel) contains all 345 observations. Each width ran in
a fresh process in ascending order with five timed samples per case.
Width zero uses stock `lapply`. At width one the branch runs maps
serially and explicit futures on one worker. At larger widths the
branch uses direct workers throughout. The [R script](../../shared-benchmark.R)
checks results and records memory and collection counters. Per-job
times can overlap. RSS and its high water mark cover the whole process.
Elapsed times come from `proc.time()` and can round to zero. Divide
each batch time by its unit count only when reporting an average cost.

These observations describe one host and run order. Repeated samples
within a single process share its caches, heap state and worker pool.
