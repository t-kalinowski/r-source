# Testing the fork with 200 CRAN packages

On 22 December 2026 we tried one operation from each of 200 CRAN packages
on Ubuntu 24.04 x86-64. **All 200 matched stock R 4.6.2 in each of four
session scenarios and in a background job.** The fork at `c6c8fefdf3`
and stock R used the same read-only library installed by stock R. We
didn't rebuild any package.

[Results by package](results.csv) · [Worker counts](workers.csv) ·
[Operations tested](probes.R) · [Versions and archive checksums](packages.csv)

The [shared heap replay at `6a0df430f3`](../evidence/2026-12-22-6a0df430f3/validation.md#package-results)
matched all 2,218 comparisons and all 200 worker calls after the same
operation ran in the session. It included the stronger check that
`watcher` shuts down. The [previous replay](../evidence/2026-12-22-2005a248a3/validation.md#package-behavior)
ran that check separately.

## What matched stock R?

We started a fresh `Rscript --vanilla` process for each package and
scenario. A match means the uncompressed R serialization of the answer
was byte-for-byte identical to the stock result. We also checked the
package's loaded libraries. One operation per package gives evidence
for these calls on this platform. Other functions, arguments and
combinations of concurrent calls can behave differently.

| Scenario | Packages tested | Answers matching stock |
| --- | ---: | ---: |
| `serial` · Before submitting any work | 200 | 200/200 |
| `postjoin` · After `wait()` returned | 200 | 200/200 |
| `preload` · Attach first, then call from the session during a job | 200 | 200/200 |
| `active` · Attach and call from the session during a job | 200 | 200/200 |
| `worker` · Attach in the session and call in one new job | 200 | 200/200 |
| `workers2` · Release two jobs together | 174 | 348/348 |
| `workers5` · Release five jobs together | 174 | 870/870 |

That gave 2,218 matching answers across 1,548 processes including 200
stock references. All fresh references matched the ones saved for
`091949aa6e`. The [recovery test](recovery.R) also checked `renv` and
`lubridate` during a job and after cancellation and `wait()`.

The original `watcher` probe read `is_running()` immediately after
`start()`. It could return a matching
answer even when `stop()` failed and the process aborted at shutdown.
This happened on both stock R and the fork. The [current Linux probe](probes.R)
waits for a callback on a file in the session's temporary directory,
checks that `stop()` succeeded and waits for the monitor thread to exit.
The process must also exit successfully.

The [26 exclusions](repeat-exclusions.csv) apply only to the batches
of two and five. These operations can interfere by writing the same
file, temporarily changing an option, sharing a selection context or
draining the same event queue. Even among the remaining calls, `callr`
and `sass` warned about directories that another job had already
created. We compared return values, not warning streams.

## What happened on the workers?

The default policy, `threads.native = "auto"`, lets R run an unreviewed
native routine on the session thread. Other workers pause for that
call. A job can continue in parallel afterwards. If it needs the
session heap, the job instead holds exclusive access through completion.
The [worker counts](workers.csv) distinguish these paths.

| Jobs released together | Jobs observed | No exclusive access | Resumed after host calls | Held exclusive access to the end |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 200 | 44 | 41 | 115 |
| 2 | 348 | 82 | 78 | 188 |
| 5 | 870 | 205 | 190 | 475 |

For example, `vctrs::vec_group_id()` returned to the worker after one
host call in the individual test. The `ggplot2` example needed the
session heap. Which job first loads a dependency can change these
counts. Releasing jobs together tests results under contention. It
doesn't measure speedup.

### Did the workers run at the same time?

We repeated 16 expressions that had finished without promotion. Each
ran in three fresh processes at two workers and three at five, using
the same installer and stock-built packages. We checked 70,896 answers
against the stock bytes. All matched.

| Workers | Runs | CPU overlap without host calls | CPU overlap with host calls | Inconclusive |
| ---: | ---: | ---: | ---: | ---: |
| 2 | 48 | 24 | 12 | 12 |
| 5 | 48 | 27 | 21 | 0 |

The [CPU measurements](overlap.csv) use a separate timing DLL. It
recorded Linux thread IDs, wall time and per-thread CPU time around
each expression. We summed the workers' CPU times and subtracted the
largest mean cost per answer in a matching no-op control. We counted
overlap only when intervals overlapped and the adjusted CPU time
exceeded the wall time from the first start to the last finish.

This gives evidence that at least two workers ran simultaneously
during part of a run. Individual unreviewed native calls still ran
one at a time. The 12 inconclusive runs were short two-worker tests
of magrittr, vctrs, stringi and bitops. This was a selected sample.
It doesn't estimate how often an arbitrary package will run in parallel.

In an [independent repeat](overlap-repeat.csv) with the same binaries,
all 70,896 answers matched again. We observed overlap in 82 of 96 runs,
compared with 84 of 96 above. Two five-worker runs of the short magrittr
expression were also inconclusive. The selector on the [Packages page](../../../doc/native-threads-guide/packages.qmd)
shows where the repeat differed.

For the table, use the `default` rows for ranked package names at
widths two and five. Each row covers three runs. The columns
`overlap` and `host_handoffs_overlap` count runs meeting the CPU
criterion without and with host calls. The remaining rows are
one-worker and bit64 controls. The adjusted CPU ratios measure
concurrent CPU use. For speedups at fixed input size, see the
[timing examples](../evidence/examples/README.md).

### Native opt-in

In a separate diagnostic, enabling `threads.native = "concurrent"` for
all registrations matched 198 of 200 individual calls. V8 and rstan
raised R errors. An earlier stress test with that policy also found
incorrect integer formatting in bit64. Leave the default in place
unless you've reviewed the routines and their dependencies.

We tried a narrower opt-in for three registered bit64 routines,
`as_integer64_character`, `as_integer64_integer` and `plus_integer64`.
Arithmetic used three host calls per answer by default and zero with
this selection. The original expression also converts its result to
text, which still used one host call. Both policies matched 24,576
of 24,576 answers across arithmetic, formatting, distinct inputs and the
original expression at one, two and five workers. These are separate
controls, outside the 2,218 answers above.

In the separate CPU study the arithmetic-only case (`bit64_number`)
with the three selected registrations met the overlap criterion in
all six two- and five-worker runs. Measuring just the first call in
each job was inconclusive with two workers. The later calls overlapped.

See [shared state and C calls](../../../doc/native-thread-effects.md)
and the [package examples](../integration/packages/README.md).
Attaching future masks `base::cancel` and `base::resolved`, and promises
masks `base::then`. Qualify these names when using the fork's futures.

## Earlier previews

The [earlier results](results-e94a278795.csv) at `e94a278795` matched
31 of 200 worker calls. The [worker investigation](worker-study.md)
documents all 169 errors and an overlapping selection that gave the
wrong result in a separate experimental build. The unified interpreter
and host calls now let the same package binaries complete all 200
individual probes with the default policy.

### Separate check of S3 dispatch

We ran two consecutive `mtlapply()` calls with three workers in each of
five fresh sessions per preview. Each call applied `stats::start()` to
48 coda chains, separate from the ranked `coda::effectiveSize()` probe.
All 20 maps matched stock `lapply()`. On `1564cc5917`, the first map
made 347–383 requests to the session and the second made 304–398.
On `e94a278795`, the first made 19–21 requests and the second made
zero in all five trials. Counts can vary with scheduling.

```r
options(threads = 3L)
chains <- lapply(seq_len(48L), function(i) coda::mcmc(1:5, start = i))
fun <- stats::start
n0 <- thread_info()$session_requests
first <- mtlapply(chains, fun)
n1 <- thread_info()$session_requests
second <- mtlapply(chains, fun)
n2 <- thread_info()$session_requests
stopifnot(identical(first, second), identical(first, lapply(chains, fun)))
diff(c(n0, n1, n2))
```

## Binary checks

We compared [Posit's stock R 4.6.2](https://cdn.posit.co/r/ubuntu-2404/pkgs/r-4.6.2_1_amd64.deb)
with the Ubuntu installer for `c6c8fefdf3` using the
[comparison harness](run.sh) at `4651f6078e`. The tested installer's
SHA-256 was `b3acbcfd834188df0ef1f12b71050b03772eced5a1910000a081ee8c1941d16c`.
We verified all 141 native-file hashes before and after the run.

The preview [exports the same 1,258 symbols](symbols.py) as Posit's
`libR.so`, with unchanged types, binding and visibility.
Of 153 data symbols, only the internal primitive table `R_FunTab` differed
in size. It occupied 30,760 bytes in stock R and 31,480 in the fork.
None of the ranked package libraries directly imported the table.

Stock R installed
240 [Posit Package Manager binaries](https://packagemanager.posit.co/cran/__linux__/noble/2026-12-16/src/contrib/PACKAGES.gz)
built for R 4.6.0, including 40 dependencies outside the top 200.
The harness checked archive hashes, package versions, resolved package paths
and shared object hashes. Both interpreters used the same Ubuntu libraries
for package dependencies. Stock R used system BLAS and LAPACK, and the fork
used its bundled implementations.

- 101 of the 200 packages shipped 102 shared objects directly under `libs/`.
  All loaded with eager symbol resolution. The harness explicitly loaded
  the optional askpass dialog and processx client libraries. The 102 libraries
  imported 453 distinct symbols from stock R, including 32 data objects.
  The fork retained their names and symbol types, and all 32 data objects
  retained their sizes.
- With all 200 namespaces resident, [registration checks](registry.R) found
  the same 2,949 native routine names, interfaces and argument counts on both
  interpreters. The 97 libraries with registrations exposed 2,833 `.Call`,
  51 `.Fortran`, 40 `.External` and 25 `.C` entries. The other five used
  dynamic lookup. This comparison did not invoke every registered routine.
- Stock R compiled two small consumers of [BH, cpp11, StanHeaders](headers.cpp)
  and [Rcpp](rcpp.cpp) once. Both interpreters called the same binaries.

The tests ran offline. They included model fits, spreadsheet round trips,
graphics, SQL translation and JavaScript evaluation. Some packages received
local capability checks. No real credentials, external services or interactive
dialogs were used.

## Package selection

[rank.py](rank.py) queried the [RStudio CRAN mirror counts](https://cranlogs.r-pkg.org/)
for all 26,085 distinct package names in the
[16 December CRAN snapshot](https://packagemanager.posit.co/cran/2026-12-16/src/contrib/PACKAGES.gz).
It ranked downloads from **17 November through 16 December 2026**, inclusive,
with ties broken alphabetically. The [first 100](https://cranlogs.r-pkg.org/top/last-month/100)
matched the service's rolling ranking on 17 December.
[rlang had 2,228,197 downloads and rematch2 ranked 200th with 236,979](https://cranlogs.r-pkg.org/downloads/total/2026-11-17:2026-12-16/rlang,rematch2).
One mirror's downloads include automated and dependency installations and
only approximate use.

## Reproduce

Use x86-64 Linux with Docker, Bash, Python 3.11 or later, curl and dpkg-deb.
Build the tested image from the repository root with the following commands.
The checkout used to build R is separate from the updated test harness.

```sh
src=$(mktemp -d)
out=$(mktemp -d)
git archive c6c8fefdf3 | tar -xf - -C "$src"
(cd "$src" && bash tools/native-threads/build.sh 0.1.3-pre.c6c8fefdf3 "$out")
```

From `tests/native-thread/compatibility`, choose an unused output
directory and run

```sh
./run.sh /tmp/r-threads-compat
```

The script extracts stock R into that directory, verifies the pinned archives,
and runs the probes in network-disabled containers. It leaves logs, serialized
values and CSVs in the output directory and compares the results to this report.
It does not install R or packages into the host's library.

To test a new Ubuntu installer with the same packages, keep the prepared
directory and its Docker image. Choose a second unused directory and run

```sh
./run.sh /tmp/r-threads-replay /tmp/r-threads-compat /path/to/candidate.deb
```

Replay extracts the entire installer, mounts the existing package library
and both test libraries read-only, checks their hashes before and after the
run, and compares each fresh stock result with its saved bytes. It skips
downloads and package installation.

The six original scenarios appear in `results.csv`. A separate `workers.csv`
records one job for each package and batches of two and five jobs for
the 174 repeated operations. The [worker script](workers.R) releases
each batch once all jobs are running, checks for distinct worker IDs
and saves each answer. The driver checks the answers and fails if a
default scenario unexpectedly fails or differs from stock.

Each row sums the individual `thread_info(job)` counters for that batch.
`exclusive` counts jobs that ever needed exclusive access. Subtract
`promoted` to count jobs that resumed. `native_calls` and `host_calls`
count calls, not jobs. Files ending in `.jobs` retain individual counters
and errors.

Before running the sessions, the harness uses `readelf` to compare both
copies of `libR.so` and inspect the package libraries listed in `results.csv`.
`symbols.log` summarizes the differences. `symbols.csv` lists every export,
its ELF type, binding, visibility, data size and direct package imports.
The check fails if a stock symbol disappears, changes type, binding or
visibility, or changes data size. The one size exception is `R_FunTab`
when none of the package libraries imports it directly.

To independently recalculate the ranking, run

```sh
python3 rank.py > /tmp/downloads.csv
diff -u <(head -201 /tmp/downloads.csv) <(head -201 packages.csv | cut -d, -f1-3)
```
