# Validation of the shared heap at `af6c8ed70b`

All runs used Linux x86-64. The Ubuntu 24.04 package contains the same
interpreter code as the build that passed `make check-all`. The two
`.text` sections matched byte for byte. All 29 package checks returned
`Status: OK` with offline package indices.

## Unchanged packages

The [report](packages.json) covers one [selected operation](../../compatibility/probes.R)
per package. Of the 200 ranked packages, 101 have native libraries. All 2,218 results
matched their serialized stock R 4.6.2 references on the first attempt.
The [26 exclusions](../../compatibility/repeat-exclusions.csv) apply
only to the repeated operations at widths two and five.

| Run | Matches | No exclusive access | Resumed after session call | Exclusive to completion |
| --- | ---: | ---: | ---: | ---: |
| Session, before starting the pool | 200 / 200 | — | — | — |
| Session, after a job finished | 200 / 200 | — | — | — |
| Session during a job, package preloaded | 200 / 200 | — | — | — |
| Session during a job, package loaded after submission | 200 / 200 | — | — | — |
| One worker | 200 / 200 | 44 | 41 | 115 |
| Two workers | 348 / 348 | 82 | 77 | 189 |
| Five workers | 870 / 870 | 205 | 192 | 473 |

One more `proxy` call resumed than in the [first shared build](../2026-12-22-6a0df430f3/validation.md).
Its result was unchanged. These counts describe the observed execution
of those operations. They do not establish parallel safety for arbitrary
native code in a package.

All 200 worker calls also matched after a serial warmup. The separate
`watcher` test passed in 120 sessions and the warm `tidyselect` test
passed three times. The runs recorded the same offline warning from
BiocManager and temporary directory notices from callr and sass.

The study reused 240 stock package archives, including dependencies.
All 141 native library hashes, 453 imported symbols and 2,949 registrations
matched. The packaged interpreter exports 1,258 symbols. The existing
difference in the size of R's internal `R_FunTab` remains. None of
the tested libraries imports that table.

## Lifetime and execution checks

- The [native suite](../../run.sh) passed all 127 checks in the
  development build, including two optional package checks. All 125
  required checks passed in the extracted installer.
- [Shared pages](../../shared-pages.R) verifies that a worker can reuse
  slots on a page holding live results. It also checks reuse of vector
  storage across element types while the caller retains earlier results.
  [Whole-heap accounting](../../shared-heap.R) checks `gc()` totals with
  two active workers sharing an input and retaining separate 4 MiB vectors.
- [Completion](../../live-completion.R) checks 64 closures that finish
  on the same worker before the caller can receive them. The
  [stress test](../2026-12-22-6a0df430f3/stress.R) followed 4,096 closures,
  cyclic environments and shared assignments across widths 1, 2, 5 and 8.
  It passed in the regular build and under both sanitizers.
- [Direct reads](../../live-idle.R) checks the value and the counters
  for two reads of one binding during a native wait. It passed in
  24 fresh processes after failing on the earlier timing path.
- All 124 standalone tests passed under ThreadSanitizer and again
  under AddressSanitizer with leak detection disabled. Memcheck
  reported zero errors across 15 focused tests.
- The extra `--enable-strict-barrier` build passed 122 of 124 scripts.
  It reproduced the [two earlier exceptions](../2026-12-22-2005a248a3/validation.md#diagnostic-builds).
  The debug collector forces a full pass in `live-generations.R`,
  which expects a young collection. Debug checks call the custom ALTREP
  length method in `live-access.R`, which expects no call. Both
  original assertions pass in the regular and sanitizer builds.
- GCC at `-O0` and Clang 18 at `-O2` compiled the evaluator, allocator,
  thread, attribute, environment and inline sources. Minimal builds with
  threading enabled and disabled each matched all 42 installed headers
  byte for byte and all 1,256 export names and symbol types in the minimal
  stock build. Their normalized debug ABI reports matched the corresponding
  first shared builds.

## Ubuntu installer

The tested package is `r-4.6.2-threads` version
`4.6.2-0.1.3-pre.af6c8ed70b`, architecture `amd64`. Its SHA-256 is
`557382d0aed6e8b2833cdad83c47e4213acb776edbcb292b88ca02e33034d2fb`.
In a disposable offline container, rig installed it from a local URL.
The [installed examples](../../distribution.R) and a separate background
job via `rig run` passed. Stock R 4.6.2 remained the default throughout
installation and removal.
