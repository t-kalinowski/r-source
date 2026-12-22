# Native thread validation

The package checks cover the Linux/glibc preview at `e94a278795` on
Ubuntu 24.04 x86-64. The starting point is R 4.6.2 at
`e85781e32cde2aa7021b921ee183972bd7988448` (SVN revision 90785).

## What works with existing packages?

The [package study](../tests/native-thread/compatibility/README.md)
selected the 200 most downloaded packages on the RStudio CRAN mirror
from November 17 through December 16, 2026. Download counts include
automated installations and dependencies. We ran one operation per
package in stock R 4.6.2 and in the packaged fork using the same
binaries built for R 4.6.0.

| Where the operation ran | Matched the stock result |
| --- | ---: |
| In a fresh session | 200/200 |
| After `wait()` | 200/200 |
| With a job running, package already loaded | 199/200 |
| With a job running, loading the package for the first time | 198/200 |
| On a worker, package already loaded | 31/200 |

The session failures involved `lubridate` and `renv` changing the
process locale. All 169 unsuccessful worker calls raised errors.
Of these, 81 reached a native routine without a worker registration.
See the [results and first errors by package](../tests/native-thread/compatibility/results.csv).
Each match covers the operation tested. Broader compatibility and
worker safety require more testing.

In a [separate S3 test](../tests/native-thread/compatibility/README.md#separate-check-of-s3-dispatch)
we applied `stats::start()` to 48 coda chains on three workers. The
first map needed 19–21 session requests. The repeat needed zero in
all five trials, down from 304–398 on `1564cc5917`. Both builds returned
the same values as stock R.

All 102 shared libraries from 101 ranked packages loaded unchanged.
The packaged fork provided all 1,258 symbols exported by Posit's stock
`libR.so`, including all 453 imported by those libraries. With all
200 namespaces loaded, the two runtimes reported the same 2,949 native
registrations. Among 42 installed headers only the version macros in
`Rversion.h` differed from the Posit build.

A [second comparison](../tests/native-thread/evidence/2026-12-22-e94a278795/README.md#binary-interfaces)
used the fork at `e94a278795` and stock R, with matching version
macros, compiler settings and configure options. All 42 installed headers
were byte-identical and both builds exported the same 1,256 symbols.
The internal object header and native registration record use previously
unused space. The bytecode stack entry has a struct tag for forward
declarations. The internal primitive table grew. Code relying on
private layouts or primitive offsets can break.

## How does it scale?

The [homepage examples](../tests/native-thread/evidence/examples/README.md)
run fixed inputs on a six-core i7-8700K. The table compares with `lapply()`
in the `e94a278795` preview. Each entry uses 15 measurements after warmup,
including submission and collection.

| Workload | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: |
| 3 million points, one map | 2.14× | 3.05× | 3.89× | 4.62× |
| Same points, 60 futures | 1.86× | 2.64× | 3.22× | 3.69× |
| 200 resamples of 272 values | 1.70× | 2.39× | 3.03× | 3.56× |
| 200 resamples of 17,408 values | 2.10× | 3.06× | 4.04× | 4.95× |
| 60 compiled loops | 1.94× | 2.83× | 3.71× | 4.57× |
| 60 long calls then 1,140 short calls | 1.93× | 2.82× | 3.70× | 4.56× |
| 40 maps of 200 increments | 0.96× | 1.08× | 1.18× | 1.12× |

At width one the map runs in the caller. In 15 warm five-worker runs
of the small bootstrap the workers handled all 11,805 operations on
session data themselves. The session did no work on their behalf
inside the loop. It still had to submit the jobs and collect the answers.
In a [timing build](../tests/native-thread/evidence/examples/README.md#where-the-time-goes),
starting and finishing the map took 15.9% of the elapsed time for
the small bootstrap and 0.6% for the larger one. Adding a cache write
and a progress option update to each small draw sent 400 requests
to the session. Without instrumentation, the map with writes took
10.35 ms on five workers and 5.46 ms in the caller.

The [shared lookup comparison](../tests/native-thread/evidence/examples/long-maps/shared-lookup.md)
varies which interpreter resolves `list` first. In a run with one worker,
including the caller, the instruction count fell from 184.36 million
at `bd8c3c0f12` to 146.91 million at `1564cc5917`. We also traced a
worker publishing a location and the session reading it, then reversed
the order.

An earlier [instruction profile](../tests/native-thread/evidence/examples/README.md#instruction-counts)
compared `bd8c3c0f12` with `bfc25110c7`. On the small bootstrap the
extra instructions across the process fell from 16.24% to 0.29% at
two workers and from 18.67% to 1.25% at five.

A [CPU control](../tests/native-thread/evidence/examples/README.md#why-isnt-speedup-linear)
ran five independent stock R processes on separate physical cores.
Each took 7–12% longer than one process alone. The difference depends
on the workload.

The [matching builds](../tests/native-thread/evidence/2026-12-22-e94a278795/README.md)
use longer loops and include serial overhead with and without an
idle pool. A compiled loop of 60 calls with 131,072 additions each
took 164 ms on stock R, 135 ms on the fork at width one and 29 ms
with five workers. With four idle workers, serial medians ranged from
0.5% lower to 1.2% higher than the fork before starting the pool.

## Runtime checks

All 119 native-thread checks passed on the installed `e94a278795`
package, including a check that the caller can poll during S3 dispatch
without adding session requests. The same runtime passed all 119 checks
in a minimal build and under AddressSanitizer with leak detection disabled.
Fourteen targeted checks, including the bootstrap example, passed under
ThreadSanitizer. Memcheck reported zero errors while a worker retained
grouped values after the session removed their bindings and collected
garbage.

In a [12-draw bootstrap](../tests/native-thread/evidence/examples/README.md#bootstrap-coordination-before-and-after)
at four workers, the classed cache went from a median of 1,105 session
requests on `63aab4ed51` to 24 on this build. The elapsed time fell
from 21.00 to 15.86 ms, including an explicit `gc()`. At every width
from two to five, both cache variants made 24 requests per run. Scoring
alone made zero.

The upstream `make check-all` run completed at `e94a278795` with all
29 base and recommended package checks reporting `Status: OK`. The
executable code in `libR.so` matched the installed package byte for
byte. The container used local copies of the CRAN and Bioconductor
indexes to check documentation links offline. A separate stress test
completed 17,920 shared replacements with concurrent readers and GC.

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

## Native integrations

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
In a disposable Ubuntu installation, `rig add --without-pak` installed
the package from a loopback URL and `rig rm` removed it. Stock R 4.6.2
remained the default.

The workflow also targets ARM64. The instructions for Apple silicon
and Windows x64 use Docker Desktop with Linux containers. The checks
above cover Linux x86-64 only.
