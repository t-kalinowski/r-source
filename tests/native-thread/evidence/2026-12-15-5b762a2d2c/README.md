# Benchmark run on 2026-12-15

The stock build is R 4.6.2 at `e85781e32cde2aa7021b921ee183972bd7988448`.
The candidate is `5b762a2d2cdf1fdcfc45ce9aae64b998d2ff1e07` on
`native-threads-r-4.6.2`. Both use the reference BLAS, GCC/GFortran 13.3,
`-g -O2` and the same configuration.

```sh
configure --enable-R-shlib --with-x=no --without-recommended-packages \
  --with-readline=no --with-tcltk=no --without-aqua --disable-java
```

The Linux x86-64 host has glibc 2.39 and an Intel Core i7-8700K with
six physical cores and twelve hardware threads. This is one machine's
development run. Small timing differences are sensitive to other workloads.

From the source root, set `STOCK` and `BUILD` to the two build directories.

```sh
taskset -c 4 python3 tests/native-thread/run-serial-comparison.py \
  "$STOCK/bin/Rscript" "$BUILD/bin/Rscript" --output serial
tests/native-thread/run-parallel.sh \
  "$BUILD/bin/Rscript" "$STOCK/bin/Rscript" parallel
```

The serial logs include the session information and 14 samples per build.
The parallel CSV files contain the five warmed samples per width for each
map workload and the additional startup, scheduling and data-transfer
measurements. Width zero denotes unmodified R. Width one maps serially.
RSS is the resident memory of the entire process at the time of sampling.
The Quarto guide reads the CSV medians and the serial JSON summary.
