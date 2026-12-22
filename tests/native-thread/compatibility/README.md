# Testing the fork with 200 CRAN packages

On 21 December 2026 UTC, all 200 packages attached to the preview at
`e94a278795` and matched stock R 4.6.2 for one operation each, both
before starting work and after a job finished. The two interpreters used
the same read-only package library. No package needed recompilation.

This gives evidence for ordinary package use on Ubuntu 24.04 x86-64. A single
operation per package cannot establish full ABI compatibility, thread safety,
or compatibility on another platform.

[Per-package results](results.csv) · [Operations tested](probes.R) ·
[Versions and archive checksums](packages.csv)

## What worked

Each row used 200 fresh `Rscript --vanilla` sessions. A match means the
uncompressed R serialization of the selected result was byte-for-byte
identical to the stock result. Versions 0.1.1 and 0.1.2 produced the same
1,028 serialized values, including the stock references. They also produced
the same errors. All 1,024 values common to 0.1.0 and 0.1.1 matched.

We repeated all six scenarios with the same package binaries on eight
0.1.3 previews. We tested `4ee7de0fa5` and `8f93a531c6` on 19 December
2026. On 20 December, we tested `8a5f4231b8`, `668a9d7600`, `5e28d7be65`
and `bd8c3c0f12`. On 21 December, we tested `1564cc5917` and
`e94a278795`. All eight matched the 1,028 serialized values from 0.1.2
byte for byte. The same operations failed with the same errors, and all
2,949 native registrations were unchanged.

| Scenario | Attached | Matched stock |
| --- | ---: | ---: |
| `stock` · Stock R reference | 200 | Reference |
| `serial` · Fork without submitting a job | 200 | 200 |
| `postjoin` · Fork after a job finished and `wait()` returned | 200 | 200 |
| `preload` · Attach first, then call from the session while a job runs | 200 | 199 |
| `active` · Attach and call from the session while a job runs | 199 | 198 |
| `worker` · Attach in the session, then call on a worker | 200 | 31 |

While a job ran, 199 of 200 caller probes matched stock R when we attached
the package first. When we attached it during the job, 199 packages attached
and 198 returned the expected value. Two caller operations tried to change
the process locale during a job.

- `library(renv)` failed during a job. Loading it first allowed
  `renv::dependencies()` to scan a script while the job ran.
- `lubridate::ymd("2024-02-29")` failed even when lubridate was already
  attached. Parse these dates before launching a job or after waiting for it.

[The recovery test](recovery.R) reproduced both errors in one session,
cancelled the job, waited for it, and verified both operations then worked.
Attaching future masks `base::cancel` and `base::resolved`, and promises masks
`base::then`. Qualify these names when calling the fork's functions.

Four more worker calls matched stock than in 0.1.0. The withr and askpass
examples changed session options, globals wrote to a shared environment,
and jquerylib used `file.path()`. The askpass example used a mock callback.
Another 14 expressions reached a different first error. Repeating each of
these 18 operations in a fresh session reproduced its outcome.

| First worker restriction | Expressions |
| --- | ---: |
| Native call without matching registration for workers | 81 |
| Unsupported operation, including `file.exists()` and `Sys.getenv()` | 67 |
| Unforced shared promise | 11 |
| Attempt to load a namespace | 7 |
| Write to a compact sequence | 2 |
| Access to the session's random seed | 1 |

These 169 errors apply to the selected expressions. Other operations in
the same package can take different paths. The [worker investigation](worker-study.md)
traces the first blocked calls, measures changes to R with the same package
binaries, and shows a wrong result when two selections overlap in an
experimental build. See also the [worker restrictions](../../../doc/native-threads.md)
and [examples for package authors](../integration/packages/README.md).

## Separate check of S3 dispatch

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
with the Ubuntu installer for `e94a278795`. All 1,960 files in its R tree
matched those in `r-threads:0.1.3-pre.e94a278795` (`5cfcea72cc74`).
We compared the results with the `1564cc5917` preview (`ef560fb45e92`).
Earlier runs used 0.1.2 (`cb96772fba6a` at `0a637ae952`), 0.1.1
(`f3457a12c726` at `e4b7e5921b`) and 0.1.0 (`e009aabd3c7e`).

The preview [exports the same 1,258 symbols](symbols.py) as Posit's
`libR.so`. Its exports matched the previous preview. Both omit the three
fork-only functions used by the isolated evaluator in 0.1.2.
Of 153 data symbols, only the internal primitive table `R_FunTab` differed
in size. It occupied 30,760 bytes in stock R, 31,520 in 0.1.2 and 31,480
in both previews. None of the package libraries below directly imported
the table or any of the three removed functions.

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
Load the preview image with `docker load -i r-threads-0.1.3-pre.e94a278795-amd64.tar.gz`.
From this directory, choose an unused output directory and run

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
174 operations. The [26 exclusions](repeat-exclusions.csv) cover conflicts
such as writing the same file, changing a process option or draining the
same event queue. They apply only to batches. Each batch starts in a fresh
process with the default native policy. The [worker script](workers.R)
releases the jobs together after all are running, checks for distinct worker
IDs and saves each answer. The report counts byte matches, jobs that entered
exclusive execution and native calls. Files ending in `.jobs` preserve
individual counters and errors. Jobs in flight at the same time can still
run package code serially. These checks do not establish parallel speedup
or the absence of other shared state.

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
