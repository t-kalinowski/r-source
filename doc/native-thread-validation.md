# Native thread validation

These checks cover the Linux/glibc preview at `c6c8fefdf3` on
Ubuntu 24.04 x86-64, tested on 22 December 2026. The starting point is R 4.6.2 at
`e85781e32cde2aa7021b921ee183972bd7988448` (SVN revision 90785).

## What works with existing packages?

The [package study](../tests/native-thread/compatibility/README.md)
selected the 200 most downloaded packages on the RStudio CRAN mirror
from November 17 through December 16, 2026. Download counts include
automated installations and dependencies. We ran one operation per
package in stock R 4.6.2 and in the packaged fork using the same
binaries built for R 4.6.0.

| Where the operation ran | Answers matching stock |
| --- | ---: |
| In a fresh session | 200/200 |
| After `wait()` | 200/200 |
| During a job, package already loaded | 200/200 |
| During a job, loading the package for the first time | 200/200 |
| In a new worker job, package already loaded | 200/200 |
| In two jobs released together | 348/348 |
| In five jobs released together | 870/870 |

All 2,218 candidate answers matched the stock serialization byte for
byte. The [26 exclusions](../tests/native-thread/compatibility/repeat-exclusions.csv)
apply only to the two repeated scenarios. They cover conflicts such
as sharing the same file or changing a session option. Repeated
`callr` and `sass` examples warned about shared directories. The
[earlier study](../tests/native-thread/compatibility/worker-study.md)
matched 31/200 individual worker probes at `e94a278795`.

**When did the workers run in parallel?** In the individual jobs,
[44 needed no exclusive access, 41 resumed after short host calls
and 115 needed the session heap](../tests/native-thread/compatibility/workers.csv).
Those 115 held exclusive access until the job finished. In a
[separate CPU study](../tests/native-thread/compatibility/README.md#did-the-workers-run-at-the-same-time)
we repeated 16 expressions that could finish without this transfer.
The workers' combined CPU time, adjusted for measurement overhead,
exceeded elapsed time in 36/48 two-worker runs and 48/48 five-worker
runs. All 70,896 answers matched. A [repeat](../tests/native-thread/compatibility/overlap-repeat.csv)
matched all the same answers and showed overlap in 82/96 runs, with
two additional inconclusive five-worker runs of the short magrittr
expression. A short host call can still serialize
a native routine while the surrounding R code runs concurrently.

Keep `threads.native = "auto"` for general use. A diagnostic allowing
every registered routine to run on workers raised R errors for V8
and rstan. A previous bit64 test found silent errors in formatting
under that policy. No single expression proves a package thread-safe.

### Binary interfaces

All 102 shared libraries from 101 ranked packages loaded unchanged.
All 141 native-file hashes matched before and after testing. The
packaged fork exported the same 1,258 symbols as Posit's stock
`libR.so`, including all 453 imported by those libraries. The
32 imported data symbols retained their sizes. With all 200 namespaces
loaded, the two runtimes reported the same 2,949 native registrations.
Of 42 installed headers, only version macros in `Rversion.h` differed
from Posit's build (SVN revision 90784).

Our [matching source builds](../tests/native-thread/evidence/2026-12-22-c6c8fefdf3/README.md#binary-interfaces)
used the same version macros, compiler settings and configuration.
The threaded build and a control with the backend disabled each
retained all 1,256 stock exports and all 42 headers byte for byte.
The debug information comparison reported changes in private types,
the larger internal primitive table and an out-of-line implementation
of `DATAPTR` in the threaded build. Code relying on private layouts
or primitive offsets can break.

## How does it scale?

The [homepage examples](../tests/native-thread/evidence/examples/README.md)
run fixed inputs on a six-core i7-8700K. Each number divides the median
time of `lapply()` in the packaged fork by the median time at the given
width. We took 15 measurements after warmup, including submission and
collection. At width one `mtlapply()` runs in the caller. A future runs
on a worker even at width one.

| Workload | 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 3 million points, one map | 0.93× | 2.05× | 2.94× | 3.73× | 4.46× |
| Same points, 60 futures | 1.04× | 1.81× | 2.57× | 3.14× | 3.60× |
| 200 resamples of 272 values | 0.96× | 1.83× | 2.59× | 3.24× | 3.87× |
| 200 resamples of 17,408 values | 0.92× | 1.93× | 2.82× | 3.74× | 4.57× |
| 60 compiled loops | 1.00× | 2.13× | 3.10× | 4.07× | 5.02× |
| Same loops with a free variable | 1.00× | 2.67× | 3.93× | 5.18× | 6.38× |
| 60 long calls then 1,140 short calls | 1.00× | 2.14× | 3.12× | 4.11× | 5.04× |
| 40 maps of 200 increments | 1.00× | 1.14× | 1.31× | 1.44× | 1.38× |

**Which baseline matters?** The smaller bootstrap took 5.11 ms in
the fork with `lapply()`, 3.77 ms with stock R and 1.32 ms with
five workers. That makes the parallel result 3.87× as fast as the
fork's serial result and 2.85× as fast as stock R. Five workers
estimated π 4.26× as fast as stock R. Stock R won on the tiny maps,
3.10 ms versus 3.43 ms with five workers. The separate single-worker
control for the free variable took 177.17 ms on a worker and 245.01 ms
in the session. That difference contributes to the 6.38× speedup.

The [matched builds](../tests/native-thread/evidence/2026-12-22-c6c8fefdf3/README.md)
used the same compiler settings. A longer map of 60 loops with
131,072 additions each took 164 ms in stock R, 180 ms in the fork
at width one and 37 ms with five workers. Before starting the pool,
the fork's serial arithmetic, closure and allocation benchmarks took
33–40% longer than stock. With four idle workers the five serial
medians changed by −0.6% to +2.9% relative to the fork with no pool.

The [follow-up profile](../tests/native-thread/evidence/2026-12-22-0a1e91c538/README.md)
traced the serial slowdown to stack and heap selection, thread-local
counters and ownership checks. At `0a1e91c538` the gaps to stock
were 1.0% for arithmetic, 10.4% for closures and 10.1% for allocation.
Four idle workers changed the medians by at most 1.2%. The runtime
guide shows this newer run. The preview measurements above still
describe `c6c8fefdf3`.

**Where did the time go?** Across 15 warm five-worker runs of the
small bootstrap, each map counted 11,805 operations on shared data
and zero requests to the session. The [instruction profile](../tests/native-thread/evidence/examples/README.md#instruction-counts)
counted 44.34 million instructions at width five and 41.37 million
at width one, a 7.19% difference. Running the entire map on a single
worker already accounted for a similar difference. The extra work
includes locating shared bindings and keeping borrowed values alive.

In a [timing build](../tests/native-thread/evidence/examples/README.md#where-the-time-goes),
starting and finishing the map took 14.3% of the elapsed time for
the small bootstrap and 0.6% for the larger one. A [CPU control](../tests/native-thread/evidence/examples/README.md#why-isnt-speedup-linear)
ran five independent stock R processes on separate physical cores.
Median time per process rose by 7.5–10.4% depending on the workload.

With a cache write and a progress option update on every small draw,
the session handled 400 requests. In a [paired test](../tests/native-thread/evidence/examples/README.md#when-can-the-cache-wait)
the live updates took 13.92 ms with five workers. Filling the cache
once in the caller after the map took 1.44 ms including publication.
Only the first version reports progress during the map.

## Runtime checks

The [native thread runner](../tests/native-thread/README.md) passed
all 123 checks against the extracted installer. These include 122 R
scripts and the lifecycle suite. The clean threaded build also passed
two optional checks with unchanged packages, for 125 checks in total.
The runtime at `0964589760` is the same as in the installer. We built
with and without the thread backend and verified the serial build
rejects worker submission.

* All 122 R scripts passed under ThreadSanitizer and under
  AddressSanitizer. Leak and stack-use-after-return detection were
  disabled for AddressSanitizer.
* Memcheck reported zero errors in the
  [host handoff](../tests/native-thread/legacy-native.R),
  [concurrent C API](../tests/native-thread/concurrent-native.R) and
  [shared dots](../tests/native-thread/native-dots.R) tests.
* A separate stress test checked 17,920 shared replacements with
  concurrent readers and collection on two, four and eight workers.
  It used interpreted and compiled functions.
* Upstream `make check-all` finished with all 29 base and recommended
  package checks reporting `Status: OK`. The executable section of
  `libR.so` matched the installed library byte for byte. The container
  ran offline with local CRAN and Bioconductor indexes. Some optional
  packages were unavailable for documentation cross-references.

In the [12-draw bootstrap](../tests/native-thread/evidence/examples/README.md#bootstrap-coordination-before-and-after)
at four workers, the classed cache went from a median of 1,113 session
requests on `63aab4ed51` to 24 on this build. The elapsed time fell
from 20.88 to 16.44 ms, including an explicit `gc()`. At every width
from two to five, both cache variants made 24 requests per run. Scoring
alone made zero.

### Earlier checks at `1564cc5917`

The upstream checks passed on this build too.
All 119 checks in the [native thread runner](../tests/native-thread/README.md)
passed with the packaged runtime and with AddressSanitizer (leak detection
disabled). The [lookup checks](../tests/native-thread/live-lookup.R)
include calls through lexical masks, a change to a function during a
map and 32,768 names across collections. Memcheck reported no errors
in three runs covering lookup, rebinding and 17,920 replacements with
concurrent readers.

We also ran the 119 checks on the threaded build after the configure
change at `2ead48e180`. With the worker backend disabled we checked serial
lookup and `mtlapply()` at width one.

### Earlier checks at `bd8c3c0f12`

All 119 checks passed on each of these builds.

* Minimal build with shared `libR`
* Standalone executable built without shared `libR`
* Shared build with UndefinedBehaviorSanitizer
* Shared build with AddressSanitizer, leak detection and stack use
  after return detection disabled
* Installed Ubuntu 24.04 x86-64 package

The runner includes 12 lifecycle scenarios. It builds two native
fixtures with stock R and uses those binaries unchanged in the candidate.
The checks cover live lexical lookup, shared writes, lazy arguments,
uneven maps, cancellation, continuations, GC, DLL lifetime, signals
and shutdown.

Additional runs checked 15,360 replacements across two, four and eight
workers, 12,800 updates at eight workers and pool reuse after both
SIGINT and a time limit. Memcheck with origin tracking reported zero
errors in 18 targeted runs. DRD reported zero errors in four runs.
Eight of nine Helgrind runs had no reported errors. The string test
passed its assertions and produced three Helgrind warnings about a
condition broadcast inside glibc's `pthread_cond_wait`. A standalone
pthread program with all application broadcasts under the mutex
reproduced the warning without R. No conflicting memory accesses
were reported. These checks cannot establish freedom from races or
memory errors.

Random draws and the resulting session state matched stock R for
seven generators with three seeds each. We also checked bytecode
round trips for 2,822 functions from base, stats, utils and compiler,
and exercised publication of a frame during a default argument and
reuse of partially occupied pages after collection.

## Earlier native integration checks

The [integration drivers](../tests/native-thread/integration/README.md)
exercised RStudio's session and Positron's Ark kernel. A loopback
test ran 32 single and 384 chained HTTP jobs on an 8 MiB vector
alongside Shiny tasks and renderers, errors and cancellation. The
native-thread tests in the locally patched Shiny and Plumber packages
also passed.

Two [native package examples](../tests/native-thread/integration/packages/README.md)
were built with stock R. Registering six rlang predicates was sufficient
for 7,000 direct calls and a map. The patched matrixStats code also
uses read-only access to shared input. It passed four direct jobs,
64 map tasks and error recovery. These results apply to the local
opt-in patches.

## Distribution

The [build workflow](../tools/native-threads/README.md) produces a
Debian package for Ubuntu and a Docker image containing the same
package. Locally the x86-64 build passed the distribution checks with
both `R` and `Rscript`. The saved image was loaded and tested again.
All 1,960 files in the R tree matched the extracted installer.
In a disposable Ubuntu installation, `rig add --without-pak` installed
the package from a loopback URL. During removal, dpkg warned that the
`etc` directory still contained files. `rig rm` finished removing the
fork's directory and stock R 4.6.2 remained the default.

The workflow also targets ARM64. The instructions for Apple silicon
and Windows x64 use Docker Desktop with Linux containers. The checks
above cover Linux x86-64 only.
