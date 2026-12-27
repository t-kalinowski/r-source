# Stopped validation checkpoint

Work stopped at the user's request on 27 December 2026. The running
validation sessions and package-check container were terminated. Final
benchmark timings and the installed-package CPU study have not started.

The compiled runtime is `6f25a797c5`. Later commits update documentation
and the dispatch profiler, with no changes to that runtime's C source.
The exact captured state is in [status.json](status.json).

| Component | Recorded result |
|---|---|
| GCC 13 regular, GCC 14, ASan, UBSan and Ubuntu installer | Each passed the same 137 public checks, including 20 lifecycle scenarios |
| TSan | Build completed and 46 of 137 public checks passed before interruption |
| Strict-barrier build | Not started |
| Regular, GCC 14 and native-disabled upstream suites | Each recorded 71 successful results |
| Upstream developer groups | All eight groups completed |
| Upstream `test-Gct` | All nine output comparisons passed |
| Heap-limit supplements | All 225 checks passed across five builds |
| Scheduling and startup supplements | All 90 distinct case/build pairs passed |
| Write-barrier compilation | All 23 changed C files compiled without warnings |
| Serial comparison | The 1,272-case fixture and 80-map checks passed on the regular build |
| Native-disabled serial comparison | All 1,272 recorded values matched stock byte for byte |
| Embedding and event loops | RStudio, Ark, dynamic loading, 32 single and 384 chained HTTP jobs, and Shiny checks passed |
| Offline guide | All 12 pages rendered and four viewport checks passed with the fresh regular build |
| Cleanup and leaks | Eight cleanup scenarios passed on regular and all three sanitizer builds, and six ASan leak checks passed |
| Installed compatibility | 1,548 processes produced 2,218 byte matches across 200 packages |
| Installed startup retry | Passed with the container's original pipe descriptors preserved |
| Installed upstream package checks | 28 of 29 passed, with `mgcv` interrupted |
| Final installer audit and versioned site | Incomplete |
| Final benchmark campaign | Not started |

The scheduling log contains 90 driver pass entries and echoes five
additional fixture pass messages. The interrupted TSan wrapper wrote a
zero exit marker during
teardown. The suite has only 46 passing entries and remains incomplete.

The rebuilt installer's SHA-256 is
`d33cac1fadb38ebf89440cc6be7999367ea3482c2c0bbd01dcbb2d9e2c436cb1`.
Its local artifact path is recorded in `status.json`. The final installed
prefix and executable-section audit did not run to completion. The
observed package access counts are in [package-workers.csv](data/package-workers.csv).

The [workflow sources](workflows/) preserve the fresh-build launcher,
installer build and audits, final benchmark launcher, trace checks and
supplemental checks. These scripts retain their original local study
paths and dependencies under `/tmp/r-runtime-20261227.Wec78avK`.
That directory also retains the compiled libraries and full raw outputs.
Interrupted suites need a fresh output directory when continued. The
build launchers create their target directories once.

The [report drafts](drafts/) and guide patch remain unfinished. Their
earlier status text can lag this checkpoint. `status.json` and the saved
logs record the state when work stopped. The guide patch is unapplied,
and no preview CSV fixture is committed.

`SHA256SUMS` records the saved workflow, data and log files. Compiler
settings and library identities are preserved with the checkpoint.
Generated compiler settings, logs and draft records retain their
original whitespace.
