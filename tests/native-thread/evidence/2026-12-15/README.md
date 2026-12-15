# Validation checkpoint: 2026-12-15

The source branch is `native-threads-r-4.6.2`, based on upstream
`e85781e32cde2aa7021b921ee183972bd7988448` (R 4.6.2, SVN 90785).
The Shiny fork is at `85fb08eeed56d706f5ba170f2d4c6a4109b29b7e`;
the Plumber fork is at `67fe4682cecb3978fffaa4e07519c6e7b6c3a7a4`.

The host used Linux 6.8.0-155-generic x86_64, glibc 2.39 and
GCC/GFortran 13.3.0. The pristine and candidate builds used identical
`--enable-R-shlib --with-x=no --without-recommended-packages
--with-readline=no --with-tcltk=no --without-aqua --disable-java`
configuration with the default `-g -O2` flags and R's reference BLAS.
The installed candidate used a private prefix with X11, readline and
Tcl/Tk enabled. Its recommended packages were copied unchanged from the
host's stock R 4.6.2 installation. The caller's package library was kept.
Logs are gzip-compressed without timestamps; CSV and JSON remain plain text.

- `upstream-check.log.gz` and `candidate-check.log.gz`: exit status 0 for
  `make check` in each build.
- `candidate-suite.log.gz` and `ubsan-suite.log.gz`: all 51 runner checks
  passed. The UBSan build used
  `-fsanitize=undefined -Werror=implicit-function-declaration
  -Werror=incompatible-pointer-types -Werror=int-conversion` for C code
  and `UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1`. No UBSan
  runtime diagnostic appeared in the per-test logs.
  `candidate-native-workers.log.gz` and
  `ubsan-native-workers.log.gz` record the nested C handler case.
- `asan-serial.log.gz` and `asan-startup.log.gz`: serial execution passed
  in the ASan build. Worker startup aborted because a second ASan
  runtime in a `dlmopen` link map overlapped the existing shadow map.
  ASan did not run on worker jobs.
- `embed.log.gz`: RStudio Session 2026.07.1+147 and Positron Ark
  0.1.252+264.d90873c passed the public R API embedding probe.
- `loopback.log.gz`: one-process HTTP integration passed with the local
  Shiny and Plumber forks. `shiny-suite.log.gz` and
  `plumber-native.log.gz` passed. `plumber-suite.log.gz` records two
  unrelated parser errors from missing optional `geojsonsf`.
- `serial/`: two seven-sample batches per build in
  pristine/candidate/candidate/pristine order. The JSON file has medians
  and ranges; raw process logs retain the full session information.
- `exported-symbols.json`: `compare-symbols.py` found no removed
  upstream dynamic symbols or symbol type changes.
- `parallel/`: five warmed samples per width in separate processes.
  The seven raw CSV files cover pristine width zero and candidate
  widths one, two, four, six and eight. `medians.csv` summarizes
  elapsed time, CPU time, GC, RSS and bridge counters.

The scripts that produced these records are in
[tests/native-thread](../../README.md). The interpretation and limits are
in the [validation report](../../../../doc/native-thread-validation.md).
