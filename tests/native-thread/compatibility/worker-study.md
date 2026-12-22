# Why 169 examples stopped on a worker at `e94a278795`

This investigation predates the unified interpreter. See the
[current results](README.md) for the repeat with unchanged package binaries.

On 22 December 2026 we repeated the [200-package study](README.md) on
Ubuntu 24.04 x86-64. All 200 [examples](probes.R) matched stock R 4.6.2
when run in the main session before starting a job or after joining one.
The packaged preview at `e94a278795` matched 31 on a background worker.
We reproduced all 169 first errors.

An experimental build of R reached
157/200 on individual calls with unchanged package binaries. In a separate
test of that build, `tidyselect` silently returned the wrong column when
two selections overlapped. A match on a single call does not establish
that a package is safe to use concurrently.

[Per-package results](worker-study.csv) · [Package versions](packages.csv) ·
[Original errors](results-e94a278795.csv)

## What stopped the first call

We grouped `quadprog`'s `.Fortran` call with the other native interfaces.
The original table counts it among the 67 unsupported operations. The
last three columns show what happened to each group in the experimental
build. A native handoff means the main thread ran a native routine on
the worker's behalf. Both groups of matches could still ask the session
for other work, such as loading a namespace.

| First restriction | Initial errors | Matched without native handoffs | Matched with native handoffs | Still failed |
| --- | ---: | ---: | ---: | ---: |
| Native routines | 82 | 0 | 70 | 12 |
| File and process queries such as `file.exists()` and `Sys.getenv()` | 25 | 6 | 8 | 11 |
| Other base R functions such as `topenv()`, `trunc()` and `range()` | 22 | 7 | 7 | 8 |
| Unforced shared promises, including 10 uses of three datasets | 11 | 4 | 3 | 4 |
| Connections, file creation and `system()` | 10 | 5 | 1 | 4 |
| Loading a namespace | 7 | 2 | 4 | 1 |
| S4 dispatch and slot access | 7 | 4 | 1 | 2 |
| Date parsing with `strptime()` | 2 | 0 | 2 | 0 |
| Writable access to a compact sequence | 2 | 0 | 2 | 0 |
| Reading the session's `.Random.seed` | 1 | 0 | 0 | 1 |
| **Total** | **169** | **28** | **98** | **43** |

Of the 98 examples that needed a native handoff to match, 28 first
stopped somewhere else. For example, `stringr` first needed the
`vctrs` namespace. After we loaded it, the worker reached a native call.

Of the 82 first native calls, **42 came from another package or R itself**,
36 from the package's own library, and four from the test programs
compiled with stock R for [BH, cpp11, StanHeaders](headers.cpp) and
[Rcpp](rcpp.cpp). The interfaces were 78 `.Call`,
two `.External2`, one `.External` and one `.Fortran`.

Of the 81 calls checked by the worker's [native routine policy](../../../src/main/dotcode.c),
73 resolved to ordinary registered routines without a worker opt-in.
Six used a string name and two a raw address. The generic error about
argument counts can mislead. The worker counted `PACKAGE = "yaml"` as a
ninth argument. Stock R passes eight. The `data.table` routine `Cchin`
has variable arity. Correcting those counts alone would still leave both
routines without a worker opt-in.

`rlang` was the first native restriction in 28 examples, including
`dplyr` at `ffi_enquo` and `tibble` at `ffi_quos_interp`. When we traced
the complete examples on the session thread, 22 of those 28 also used
other libraries. The first blocked call in `ggplot2` was S7's
`class_type_`. Its foreground run reached 76 distinct native targets.

## What helped without changing packages

On the preview, loading a missing namespace or forcing the required
dataset before submitting the job raised the score to **37/200**.
We attached the package as usual, then ran just the setup for that
example in the main session.

| Setup before submission | Examples that then matched |
| --- | --- |
| `invisible(mtcars)` | car, lmtest, modelr |
| `invisible(carData::Duncan)` | carData |
| `loadNamespace("rematch")` | cellranger |
| `loadNamespace("tools")` | mime |

Eleven other examples reached a second restriction. Running each whole
example in the caller first, then resetting the seed, gave **38/200**.
That repeats any side effects and is useful only as a diagnostic.

With targeted setup and the original native rules, the experimental base
operations brought the score to **43/200**. The extra matches were
`scales`, `pkgconfig`, `backports`, `zoo`, `mvtnorm` and `gtools`.
Having the session handle process queries brought it to **46/200**.
All three new matches (`otel`, `rappdirs` and `BiocManager`) used
`Sys.getenv()`. The `rappdirs` example also used `Sys.info()`.

## What changed without caller preparation

The following runs started fresh with the original package setup. Each
row adds to the previous row. Each example ran once in a new process
using `wait(background(probe))`. The worker could ask the session to
perform an individual operation. We never restarted a failed expression.
A match required exactly the same uncompressed serialized value as stock R.

| First successful stage in the CSV | Change to R | Matched | Gained |
| --- | --- | ---: | ---: |
| `preview` | Original worker rules | 31 | |
| `primitives` | Run 13 more base operations locally and read compact inputs to `c()` without requesting write access | 37 | 6 |
| `queries` | Ask the session for selected process, file and time queries | 40 | 3 |
| `native` | Keep reviewed routines on workers and route other native calls to the session | 97 | 57 |
| `connections` | Handle connections, local files, parsing and serialization in the session | 105 | 8 |
| `lazy` | Load namespaces on demand for `::` and let the session force inactive promises | 129 | 24 |
| `dispatch` | Provide S4 generic dispatch, slot reads and more base conversions | 143 | 14 |
| `frames` | Check missing arguments in published frames and route shared environment attribute changes to the session | 153 | 10 |
| `classes` | Add S4 class queries, slot assignment, raw conversion and bitwise operations | 157 | 4 |

The final run repeated with the same 157 values and 43 errors. Restoring
the original native-call restrictions while keeping the other changes
gave **59/200**. Exactly 98 matches depended on forwarding a native call.
Among those, 40 used one native handoff each. The `data.table` example
used 65, `dplyr` 134 and `tidyr` 241. The session executes these calls
serially and can pause other workers. Counts alone cannot predict speedup.

The CSV's `prepared` column refers to the preview with targeted caller
setup. `native_gate` is the 59-match control. `experiment`, `last_error`
and both request counts describe the 157-match run. Counts include work
before a failure. The instrumentation counts forwarded operations and
option requests. It omits other coordination such as collection.

The separate `caller_frame` experiment exposed the immediate worker
caller to native callbacks. It fixed a small test of `R_GetCurrentEnv()`
and `parent.frame()`. The score was 156. It gained `rvest` and `roxygen2`
and lost `data.table`, `V8` and `readr`. Preserving the immediate frame
does not reproduce the full call stack.

Of the 43 remaining errors, five stopped at namespace registration and
nine at `setwd()`, `system()` or `Sys.setlocale()`. Another four involved
promises already under evaluation. Some examples reached a different
R error. For example, `ggplot2` could no longer find `enquo0`. The last
column of the CSV records the observed error for each.

## What broke under concurrency

We repeated 30 selected successful examples with `mtlapply()` in three
fresh processes per width, with four inputs per worker. All 90 maps
with two workers succeeded. With five workers, 89 of 90 succeeded.
One `tidyselect` map raised an error. All 2,500 returned values matched
stock R. The failed map returned none of its 20 values. These maps
repeated identical inputs, which can conceal interference.

We then used different column orders and controlled the order of the
two calls without sleeps. A worker entered `tidyselect::with_vars()`
with `c("apple", "berry")`. The session entered `eval_select()` on a
data frame with `berry` first. While that selection was active, the worker
ran `starts_with("a")`. **It returned 2. The correct position was 1.**
The worker alone returned 1. The preview rejected the native call before
the overlap.

In tidyselect 1.2.1 the helpers read the package's shared `vars_env`.
Restoring its previous value on exit still allows another selection to
observe the temporary value. Serializing each individual write or each
native call leaves the two selections free to interleave.

For this workflow, select the columns once in the caller and map over
the resulting data. For the runtime, separate direct worker support
from calls that require the session. Keep an entire stateful operation
in the caller when it needs exclusive access across multiple calls.
Test with different inputs, overlapping calls, errors and cancellation
before enabling a new path by default.

## Priorities at the time

1. Start with local base operations and read-only access to compact
   sequences. Test shared-frame argument checks separately. Even
   `missing(x)` can trigger the check for writable binding locations
   after a worker publishes its frame.
2. Give the session sole responsibility for cold namespace loads and
   lazy package data. Check for recursive waits before generalizing this
   to arbitrary promises with user code.
3. Test an explicit compatibility mode for existing binaries. Hand off
   one evaluated native call at a time, preserve argument matching,
   visibility and conditions, and keep reviewed operations on workers.
   Never retry an expression that may already have changed state.
4. Prioritize frequent routines for direct execution after reviewing
   their callees and use of R's C API. A runtime list tied to the exact
   reviewed binary could avoid package changes. Ordinary R registration
   alone says nothing about thread safety. The
   [matrixStats experiment](../integration/packages/README.md) shows why
   some routines also need changes to the way they access R objects.
