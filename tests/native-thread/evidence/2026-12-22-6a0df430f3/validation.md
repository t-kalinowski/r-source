# Shared heap validation on Linux x86-64

The runtime at `aef1953efd` and the documentation at `6a0df430f3` were
built from the R 4.6.2 fork. All comparisons used Linux x86-64.

## Lifetime and reuse

- The [joint collection test](../../shared-heap.R) parks two workers,
  each with a private 4 MiB vector and 16,384 pairlist cells. The
  caller's full collection now sees the additional 8 MiB, counts the
  common input once and reports the same usage in the verbose log and
  the returned table. Dropping the futures leaves both vectors alive.
  Dropping the results allows their storage to be reclaimed.
- The [reuse test](../../shared-pages.R) holds 256 scalar results at
  once. With one warmed worker, the allocator at `aa9ed9d3a2` requested
  256 new 8 KiB pages. The new allocator requested one. Three fresh
  processes per build produced the same counts. The test also checks
  reuse between full collections and across jobs creating temporary lists.
- The [completion test](../../live-completion.R) lets a worker finish
  64 calls before the session can publish any of them. Three rounds
  of young and full collection preserve the closures and their frames.
- [Stress test](stress.R) creates 4,096 closures at widths 1, 2, 5 and
  8, stores cyclic environments through shared bindings and checks
  values after discarding the jobs. It passed in the release build
  and under each sanitizer.

## Package results

The [machine-readable report](packages.json) covers the
[ranked package operations](../../compatibility/probes.R). All
2,218 serialized results matched stock on the first run. R loaded
the same read-only library of 200 packages and 40 dependencies.
All 141 native library hashes and 2,949 registered routines matched.

| Scenario | Matching results |
| --- | ---: |
| Serial | 200 / 200 |
| Serial after a worker finished | 200 / 200 |
| During another job, package loaded beforehand | 200 / 200 |
| During another job, package loaded after submission | 200 / 200 |
| One worker | 200 / 200 |
| Two workers | 348 / 348 |
| Five workers | 870 / 870 |

The repeated calls covered 174 packages at each width. The
[26 exclusions](../../compatibility/repeat-exclusions.csv) are
unchanged. All 200 separate worker calls after a serial warmup matched.
The `watcher` probe now verifies callback delivery, a successful stop
and exit of the underlying monitor. Its separate 120-session run passed.
The other 199 operations were unchanged. The runs logged the expected
offline warning from BiocManager and temporary directory notices from
callr and sass.

Matching answers cover the selected operations on this platform.
At width five, 205 of 870 jobs needed no exclusive access, 191 resumed
after an exclusive call and 474 switched to the session allocator.
One `proxy` job resumed where the previous build had stayed exclusive.
Its result matched. These counts do not establish that arbitrary native
code can run concurrently.

## Builds and diagnostics

- The upstream `make check-all` suite passed in an offline Ubuntu 24.04
  container. All 29 package checks reported `Status: OK`. The interpreter
  code in the build tree and installer had identical `.text` sections.
- [The native suite](../../run.sh) passed 127 checks in the development
  build and 125 in the extracted Ubuntu package. The development run
  included two optional checks of preinstalled CRAN packages.
- All 124 standalone R scripts passed under ThreadSanitizer and again
  under AddressSanitizer with leak detection off. Memcheck reported
  zero errors in 14 scripts, including the new page and lifetime tests.
  The first Memcheck process stopped during the ninth script. A separate
  run completed that script and the remaining five.
- The additional `--enable-strict-barrier` build passed 122 of 124
  scripts. Both exceptions reproduce the
  [earlier diagnostic results](../2026-12-22-2005a248a3/validation.md#diagnostic-builds).
  The debug collector forces every collection to be full, so
  `live-generations.R` observed no young pass. The debug checks in
  `live-access.R` invoke the ALTREP length callback on the custom
  seed. Both assertions pass in the regular builds.
- GCC at `-O0` and Clang 18 at `-O2` compiled the interpreter, allocator,
  attribute, environment and thread sources. The minimal builds with
  and without the native backend matched all 42 stock installed headers
  byte for byte, with identical names and symbol types for all 1,256
  dynamic exports. The normalized debug ABI reports match the preceding
  threaded and serial builds.
- The packaged build has 1,258 exports. The 453 symbols imported by
  the study's native libraries matched. The existing size difference
  for the internal primitive table `R_FunTab` remains. None of the
  tested packages imports that table.

## Ubuntu installer

The Ubuntu 24.04 package is `r-4.6.2-threads`, version
`4.6.2-0.1.3-pre.6a0df430f3`, architecture `amd64`. Its SHA-256 is
`ca3cfdea39e83c88f2af9824d534dbf9ab677390417a4a1eb8369ac30c00675f`.
A disposable offline container used rig 0.8.1 to install it from a
local URL, ran the [distribution examples](../../distribution.R) and
a separate background call via `rig run`, then removed it. Stock
R 4.6.2 remained the default.
