# Testing the fork with 200 CRAN packages

On 17 December 2026, all 200 packages attached to the idle fork and returned
the same result as stock R 4.6.2 for one operation each. The two interpreters
used the same read-only package library. No package needed recompilation.

This gives evidence for ordinary package use on Ubuntu 24.04 x86-64. A single
operation per package cannot establish full ABI compatibility, thread safety,
or compatibility on another platform.

[Per-package results](results.csv) · [Operations tested](probes.R) ·
[Versions and archive checksums](packages.csv)

## What worked

Each row used 200 fresh `Rscript --vanilla` sessions. A match means the
uncompressed R serialization of the selected result was byte-for-byte
identical to the stock result. The final build reproduced all 1,024 serialized
results from two earlier runs.

| Scenario | Attached | Matched stock |
| --- | ---: | ---: |
| `stock` · Stock R reference | 200 | Reference |
| `serial` · Fork without submitting a job | 200 | 200 |
| `postjoin` · Fork after a job finished and `wait()` returned | 200 | 200 |
| `preload` · Attach first, then call from the session while a job runs | 200 | 199 |
| `active` · Attach and call from the session while a job runs | 199 | 198 |
| `worker` · Attach in the session, then call on a direct worker | 200 | 27 |

Two caller operations tried to change the process locale during a job.

- `library(renv)` failed during a job. Loading it first allowed
  `renv::dependencies()` to scan a script while the job ran.
- `lubridate::ymd("2024-02-29")` failed even when lubridate was already
  attached. Parse these dates before launching a job or after waiting for it.

[The recovery test](recovery.R) reproduced both errors in one session,
cancelled the job, waited for it, and verified both operations then worked.
Attaching future masks `base::cancel` and `base::resolved`, and promises masks
`base::then`. Qualify these names when calling the fork's functions.

The direct worker attempted each selected expression once after caller-side
attachment. Of the 173 expressions that raised `thread_error`, 81 stopped at a
native call without a matching shared routine registration. Other errors
included access to unforced promises and attempts to change session options.
The results record the first error for each expression. These outcomes
describe the particular expressions. See [worker restrictions](../../../doc/native-threads.md).

## Binary checks

We compared [Posit's stock R 4.6.2](https://cdn.posit.co/r/ubuntu-2404/pkgs/r-4.6.2_1_amd64.deb)
with the final `r-threads:0.1.0` image (`e009aabd3c7e`). The final build
used `88ea74c8e9` plus the S3 registration of `print.thread_future`
and a help entry for `.thread_eval`. The two earlier runs used the build
before those changes (`38d5f525d5b5`).

Stock R installed
240 [Posit Package Manager binaries](https://packagemanager.posit.co/cran/__linux__/noble/2026-12-16/src/contrib/PACKAGES.gz)
built for R 4.6.0, including 40 dependencies outside the top 200.
The harness checked archive hashes, package versions, resolved package paths
and shared object hashes. Both interpreters used the same Ubuntu libraries
for package dependencies. Stock R used system BLAS and LAPACK, and the fork
used its bundled implementations.

- 101 of the 200 packages shipped 102 shared objects directly under `libs/`.
  All loaded with eager symbol resolution. The harness explicitly loaded
  the optional askpass dialog and processx client libraries.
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

Use x86-64 Linux with Docker, Bash, Python 3.11 or later, curl, dpkg-deb,
and a local `r-threads:0.1.0` image. From this directory, choose an unused
output directory and run

```sh
./run.sh /tmp/r-threads-compat
```

The script extracts stock R into that directory, verifies the pinned archives,
and runs the probes in network-disabled containers. It leaves logs, serialized
values and CSVs in the output directory and compares the results to this report.
It does not install R or packages into the host's library.

To independently recalculate the ranking, run

```sh
python3 rank.py > /tmp/downloads.csv
diff -u <(head -201 /tmp/downloads.csv) <(head -201 packages.csv | cut -d, -f1-3)
```
