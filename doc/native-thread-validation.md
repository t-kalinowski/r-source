# Validation and measurements

This page records tests of the Linux/glibc native-thread prototype.
The branch starts at the unmodified R 4.6.2 release, Git commit
`e85781e32cde2aa7021b921ee183972bd7988448` (SVN revision 90785).

For the Ubuntu 24.04 x86-64 distribution, see the
[200-package comparison](../tests/native-thread/compatibility/README.md).
It separates calls in an idle session, calls alongside a running job
and calls on a worker. The [per-package results](../tests/native-thread/compatibility/results.csv)
include versions and worker errors.

The 0.1.2 and 0.1.3 preview Ubuntu packages enable X11 and memory
profiling. Each `libR.so`
exports all 1,258 symbols in Posit's R 4.6.2 for Ubuntu, including all
453 directly imported by the 102 package libraries. Of 42 installed
headers, 41 were byte-identical. Only the revision and corresponding
file version in `Rversion.h` differed (90784 in Posit's build and 90785
in the fork). The minimal builds below omit both optional features.

## Direct workers

The [homepage examples](../tests/native-thread/evidence/examples-668a9d7600/README.md)
compare 1, 2, 4, 6 and 8 threads with `lapply()` in the 0.1.3 preview.
At eight workers the π map ran 4.23 times as fast as `lapply()` and
eight separate futures ran 4.22 times as fast. The bootstrap took
4.16 ms with `lapply()`, 2.58 ms with four workers and 2.04 ms with eight.
Timings include collecting the answers. Each example returned the same
values at all five settings.

The [bootstrap profile](../tests/native-thread/evidence/examples-668a9d7600/README.md#what-changed)
traced much of the slowdown to workers waking the session during S3
dispatch for `mean()`. In 0.1.2 the same eight-worker map took 58.85 ms.
Increasing the size of each resample from 272 to 17,408 observations
in the preview increased the eight-worker speedup to 5.47×.

Running `lapply()` first also initialized method dispatch. Without that
step, repeated eight-worker maps took 9.96 ms at `8f93a531c6` and
2.19 ms at `668a9d7600`. Workers now follow the delayed registration
on each call. They handled all 14,429 operations directly in every
repeat. The first map in a fresh process still needed the session
to load five functions and install two symbols.

At `668a9d7600`, all 160 native-thread tests passed in a minimal build,
under UBSan and with the installed Ubuntu x86-64 package. Upstream
`make check-all` passed, including 29 package checks. Seven Helgrind
tests and eight direct-only Memcheck runs reported zero errors.

Snapshot diagnostics remain unresolved. Memcheck reported 115 contexts
in the mixed `live-lookup.R` test and 116 for a single snapshot of
`42L`. Loading libc with `dlmopen` in a standalone C program reproduced
both invalid reads and conditional branches that depend on undefined
values. This leaves open whether some reports are specific to R.

## Earlier comparison with stock R

The [interactive guide](native-threads-guide/README.md) uses the
[matched measurements](../tests/native-thread/evidence/2026-12-18-e4b7e5921b/README.md)
at `e4b7e5921b`. All 160 native-thread checks passed in a minimal
build, with the undefined behavior sanitizer and with the installed
Ubuntu x86-64 package. With matching configure options, the fork
preserved the names and symbol types of all 1,256 stock `libR`
exports. The [binary interface comparison](../tests/native-thread/evidence/2026-12-18-e4b7e5921b/README.md#binary-interfaces)
found three new functions and a larger internal primitive table.

On six physical cores, 24 compiled loops over supplied arguments took
28 ms with four workers versus 66 ms with stock R. Looking up a free
variable on each iteration took 122 ms versus 245 ms. The corresponding
futures recorded one additional lookup per addition. Allocating and
indexing lists took 70 ms in both builds. Forty tiny maps took 15 ms
versus 3 ms. Serial arithmetic took about 4% longer with or without an
idle pool. See the raw data for the other workloads and sample ranges.

Targeted direct runs under Helgrind and Memcheck covered shared
lookups, collection and transfer, namespace loading, class dispatch
and selected DLL calls. Mixing in the isolated loader reproduces
Memcheck diagnostics during libc initialization on this host. See
[current validation](../PROJECT.md#current-validation) for details.

## Earlier snapshot builds and correctness

The remaining sections describe the isolated implementation. The
benchmark run at `5b762a2d2c` used separate out-of-tree builds of
that release with GCC/GFortran 13.3.0, the same minimal configure flags,
`-g -O2`, shared `libR` and R's reference BLAS. They run on the same Linux
host. The installed candidate uses a separate prefix with X11, readline and
Tcl/Tk enabled, and unchanged recommended package binaries copied from the
host's stock R 4.6.2 installation.

- Pristine and candidate `make check` completed with exit status 0.
  Environment-dependent reference differences were reported for documentation
  and plotting, as in the pristine build.
- The entire native-thread runner passed against the candidate and an
  UndefinedBehaviorSanitizer build. The sanitizer logs contain no runtime
  diagnostics. It covers eight-worker startup, ordinary and byte-compiled R
  code, local mutation, independent GC, sharing, errors, cancellation,
  continuations, native barriers, completion descriptors and process exit.
- An AddressSanitizer build ran serial R, but could not start a worker:
  `dlmopen` loaded a second ASan runtime into the worker link map and ASan
  aborted on overlapping shadow memory. This is a loader/sanitizer
  incompatibility, not a passing memory-safety check.
- Small native fixtures were compiled and installed by **pristine R**, then
  loaded without recompilation by the candidate. An opted-in `.Call` routine
  allocated and evaluated R objects on workers. The C `R_tryCatchError()`
  and nested `R_withCallingErrorHandler()` APIs worked there. A test first
  reproduced a worker crash from an unrelated external pointer passed to its
  internal bridge; the fixed runtime rejects that pointer.
- Unchanged `digest`, `jsonlite`, `data.table` and other sampled package
  binaries passed the available serial and worker tests. A loaded library of
  296 package entries remained available while background work ran. The
  exported-symbol comparison found no removed upstream symbols or type
  changes and three new worker entry points. These checks do not establish
  general package or ABI compatibility.
- The local Shiny fork passed its full available testthat suite including
  browser tests, with three existing skips. The local Plumber fork passed its
  full suite with no skips after installing its optional spatial dependencies.
  A loopback test sent 384 requests in 12 overlapping bursts to one process,
  alongside a Shiny task, typed errors and cancellation. The
  [integration guide](../tests/native-thread/integration/README.md)
  records the patches and repeatable driver.
- The installed build passed public API probes inside RStudio Session
  2026.07.1+147 and Positron Ark 0.1.252+264.d90873c. Both exercised
  background jobs, continuations, maps and eight-worker startup. RStudio
  reported that R 4.6.2 is newer than its tested maximum of 4.6.0.

## Serial throughput

Two seven-sample batches per build ran in
pristine/candidate/candidate/pristine process order. Every workload was
warmed before timing and GC ran before each sample. These are medians of
14 samples per build; overlapping ranges limit the precision of small
differences.

| Workload | Pristine, s | Candidate, s | Candidate / pristine |
| --- | ---: | ---: | ---: |
| Arithmetic loop | 0.3100 | 0.3125 | 1.008 |
| Closures | 0.2660 | 0.2575 | 0.968 |
| Allocations | 0.2025 | 0.1980 | 0.978 |
| Vector arithmetic | 0.2350 | 0.2260 | 0.962 |
| Environment lookup | 0.2200 | 0.2150 | 0.977 |

This sample shows no large serial regression. It does not prove negligible
overhead across all R code.

## Parallel ordinary R evaluation

The benchmark uses 24 independent ordinary R loops of 500,000 iterations.
The calling interpreter warms and compiles the function under R's default JIT
policy; workers retain that bytecode. Each width runs in a fresh process and
has five warmed samples. The table reports median elapsed time and RSS after
the loop workload. RSS is whole-process resident memory, including loader
instances and allocator caches.

| Workers | Loop, s | Speedup vs pristine `lapply` | RSS, MiB |
| ---: | ---: | ---: | ---: |
| 0, pristine | 1.233 | 1.00 | 70 |
| 1 | 1.258 | 0.98 | 103 |
| 2 | 0.669 | 1.84 | 145 |
| 4 | 0.355 | 3.47 | 223 |
| 6 | 0.256 | 4.82 | 301 |
| 8 | 0.286 | 4.31 | 378 |

Eight workers do not improve on six for this loop on the measured host.
Separate allocation-heavy jobs took 0.527 s on pristine `lapply` and
0.144 s at six workers. Jobs that also ran `gc()` took 0.853 s
on pristine and 0.199 s at six workers. Worker allocation and collection
can therefore overlap, though elapsed scaling is not linear.

The first submission, including pool startup, took 53 ms with one worker and
108 ms with eight workers. In a warm one-worker pool, 2,000 submissions
averaged about 8.5 microseconds each; a 1,000-job submit-and-wait sequence
averaged about 35 microseconds per job. The exact overhead varies with width.
For 100 batches of 200 trivial additions, pristine `lapply` took 8 ms while
the eight-worker `mtlapply` took 60 ms in this sample. This API is for
substantive work, not tiny maps.

## Sharing and transfer

A 32 MB numeric vector imported by a worker was recorded as 32 MB shared
input plus about 4.3 KB of descriptors and metadata. Returning that view
recorded 32 MB shared result with 568 bytes of result metadata and zero
worker copy bytes. A detached submission copied about 32 MB at capture.
A worker-created 32 MB result also transferred as shared payload. These
counters describe bridge storage and do not equal process RSS.

For a 200,000-element character vector, the initial indexed capture was
linear in the number of distinct strings. Later submissions reused the
index: about 2.6 MB of string bytes were shared with about 4.3 KB of
descriptors. Copy-on-modify and a deliberate raw-pointer native mutation
left completed snapshots and continuations unchanged.

## Limits

The current backend uses a separate `dlmopen` link map and heap per worker,
so each worker carries substantial fixed memory cost. It copies object-graph
metadata and shares supported atomic payloads; it does not share arbitrary
SEXP headers or adopt whole arenas. The backend requires Linux/glibc and
shared `libR`. Worker code has restricted dynamic lookup, S3/S4 coverage,
package loading, process-global operations and native calls. Packages must
opt in individual `.Call` routines and accept the worker-local state
contract. The main thread can pause at an unaudited native callback while
active readers finish. Custom native resources can block submission.
Cancellation is cooperative. Full CRAN validation, Windows/macOS support,
memory and thread-race sanitizer coverage and a production soak remain open.

The latest native-thread suite also covers packed list forwarding, direct
collector roots, event sets watching 512 futures without a descriptor per
future, native pointer unwinding, timestamps and durations. The ordinary
build and undefined-behavior sanitizer build passed these checks. A clean
candidate build at `5b762a2d2c` passed upstream `make check`. The benchmark
data in this report were recorded at earlier branch checkpoints. The
[matched guide run](../tests/native-thread/evidence/2026-12-15-5b762a2d2c/README.md)
contains measurements for the newer implementation. A full upstream check
of the latest source revision passed. The installed build also passed the
eight-worker public API probe and RStudio and Positron embedding checks.
The [latest validation checkpoint](../tests/native-thread/evidence/2026-12-15-a5aec42318/README.md)
contains those logs.

The test sources and benchmark runners are under
[tests/native-thread](../tests/native-thread/README.md). The
[dated evidence](../tests/native-thread/evidence/2026-12-15/README.md)
contains the raw timings, check logs and integration results for this
checkpoint. Older files in `evidence/` record earlier milestones.
