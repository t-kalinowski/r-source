# Validation checkpoint on 2026-12-15

The source revision is `a5aec42318` on `native-threads-r-4.6.2`, based on
upstream R 4.6.2 at `e85781e32cde2aa7021b921ee183972bd7988448`.
The pristine and candidate builds use the same reference BLAS and minimal
configuration described in the [benchmark record](../2026-12-15-5b762a2d2c/README.md).

- `latest-check.log.gz` records a passing `make -j5 check` in the current
  candidate build. The pristine build check also passed at the earlier
  checkpoint.
- `time-suite.log.gz` and `time-ubsan.log.gz` contain 63 passing runner
  checks each. The sanitizer build used `-fsanitize=undefined` and
  `UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1`. No runtime diagnostic
  was generated.
- `shiny-latest.log.gz` is the full fork testthat suite, including browser
  tests, with three preexisting skips. `plumber-latest.log.gz` is the full
  fork suite, with no skips.
- `host-verify.log.gz` is from the privately installed candidate with X11,
  readline, Tcl/Tk and recommended packages. Its public API probe started
  eight workers. `embed-final.log.gz` shows probes in RStudio Session and
  Positron Ark against that installation.

The [interactive guide](../../../../doc/native-threads-guide/README.md) uses
the earlier `5b762a2d2c` benchmark revision. This checkpoint adds time
values, one event descriptor per watched set and native pointer unwinding.
