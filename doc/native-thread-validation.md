# Native thread validation

These results cover the Linux/glibc runtime at `5e28d7be65` on Ubuntu
24.04 x86-64. The starting point is unmodified R 4.6.2 at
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

All 102 shared libraries from 101 ranked packages loaded unchanged.
The packaged fork provided all 1,258 symbols exported by Posit's stock
`libR.so`, including all 453 imported by those libraries. With all
200 namespaces loaded, the two runtimes reported the same 2,949 native
registrations. Among 42 installed headers only the version macros in
`Rversion.h` differed from the Posit build.

A [second comparison](../tests/native-thread/evidence/2026-12-20-5e28d7be65/README.md#binary-interfaces)
used minimal builds with matching source revisions for the version
macros, compiler settings and configure options. All 42 installed headers
were byte-identical and both builds exported the same 1,256 symbols.
The internal object header and native registration record use previously
unused space. The internal primitive table grew. Code relying on
private layouts or primitive offsets can break.

## How does it scale?

The [homepage examples](../tests/native-thread/evidence/examples/README.md)
run fixed inputs on a six-core i7-8700K. The table compares with `lapply()`
in the packaged fork. Each entry uses 15 measurements after warmup,
including submission and collection.

| Workload | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: |
| 3 million points, one map | 1.93× | 2.77× | 3.57× | 4.28× |
| Same points, 60 futures | 1.62× | 2.25× | 2.73× | 3.22× |
| 200 resamples of 272 values | 1.51× | 2.13× | 2.71× | 3.19× |
| 200 resamples of 17,408 values | 1.93× | 2.83× | 3.76× | 4.57× |
| 60 compiled loops | 1.70× | 2.50× | 3.28× | 4.00× |
| 60 long calls then 1,140 short calls | 1.67× | 2.49× | 3.28× | 4.03× |
| 40 maps of 200 increments | 0.91× | 1.08× | 1.13× | 1.09× |

At width one the map uses the session. A separate control sends the
entire loop to a single worker. The difference matters most on the
small bootstrap. A worker has more bookkeeping to do on each call
even when the session is asleep. In 15 warm five-worker runs the
workers handled all 11,805 shared operations per map themselves.

The [profile and controls](../tests/native-thread/evidence/examples/README.md#why-isnt-speedup-linear)
separate the cost of running a function on a worker from the effect of
activating more cores. Five independent stock R processes each took
8–11% longer to do the same work on five separate physical cores than
one process alone.

The [matching builds](../tests/native-thread/evidence/2026-12-20-5e28d7be65/README.md)
use longer loops and include serial overhead with and without an idle
pool. A compiled loop of 60 calls with 131,072 additions each took
164 ms on stock R and 34 ms with five workers. The serial arithmetic
test took about 4% longer on the fork than on stock R, with much the
same result before and after starting the pool.

## Runtime checks

The upstream `make check-all` run completed successfully with all 29
base and recommended package checks reporting `Status: OK`. The container
ran offline. Some online repository indexes were unreachable and some
optional documentation cross-references could not be checked.

All 119 checks in the [native thread runner](../tests/native-thread/README.md)
passed on each of these builds.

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
errors in 15 targeted runs. Under Helgrind, six runs covering strings,
concurrent evaluation, collection, lookup, mapping and ownership
completed with zero reported errors. These checks cannot establish
freedom from races or memory errors.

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
