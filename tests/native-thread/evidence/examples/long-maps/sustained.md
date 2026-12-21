# What if we make each map longer?

At `bd8c3c0f12` we increased the work until each of the first five maps took at least
400 ms in the session. **Five workers were 4.43–4.63 times as fast as
one worker** on the same inputs. They used 4.95–4.99 cores. Extra CPU
time per input accounted for 90–97% of the gap from 5×.

## Which comparison answers which question?

The [measurements](sustained.csv) compare three ways of running the same
R function in the same executable. All timings are in milliseconds.

* The session runs `lapply()`. Comparing with this column tells us how
  much time a user saves by switching to `mtlapply()`.
* One worker runs the entire `lapply()` as one input in a five-worker
  pool. This measures the worker evaluator on an otherwise quiet machine.
  Setting `options(threads = 1)` would run the map in the session.
* Five workers run `mtlapply()` on the individual inputs. Comparing
  with one worker shows how the worker evaluator scales.

| Work | Session | One worker | Five workers | vs session | vs one worker |
| --- | ---: | ---: | ---: | ---: | ---: |
| Compiled addition | 547.15 | 556.08 | 120.14 | 4.55× | 4.63× |
| Bootstrap 20,000 × 272 | 415.87 | 401.09 | 88.18 | 4.72× | 4.55× |
| Bootstrap 1,000 × 17,408 | 710.55 | 640.38 | 139.66 | 5.09× | 4.59× |
| Estimate π, 300 calls | 783.87 | 645.56 | 145.80 | 5.38× | 4.43× |
| Allocate and index lists | 662.89 | 906.04 | 202.22 | 3.28× | 4.48× |
| Return 60 full vectors | 116.75 | 131.57 | 29.88 | 3.91× | 4.40× |

The session and a worker can differ even at the same clock speed.
For π the session had a median of 125,424 minor page faults versus
8.5 for one worker. There were no major page faults. The allocations
take different paths, and we cannot attribute the whole time difference
to page faults. The list loop goes the other way. One worker is about
37% slower than the session.

## Where did the time go?

Divide the one-worker median by five. Add the difference between that
ideal and the mean CPU time per worker. The remaining elapsed time is
unused worker capacity, including dispatch, pauses, imbalance and return.

| Work | One worker / 5 | Extra CPU per worker | Idle | Elapsed | Cores used |
| --- | ---: | ---: | ---: | ---: | ---: |
| Compiled addition | 111.22 | 8.17 | 0.75 | 120.14 | 4.97 |
| Bootstrap 20,000 × 272 | 80.22 | 7.13 | 0.83 | 88.18 | 4.95 |
| Bootstrap 1,000 × 17,408 | 128.08 | 11.19 | 0.40 | 139.66 | 4.99 |
| Estimate π, 300 calls | 129.11 | 15.60 | 1.09 | 145.80 | 4.96 |
| Allocate and index lists | 181.21 | 19.01 | 2.01 | 202.22 | 4.95 |
| Return 60 full vectors | 26.31 | 2.91 | 0.66 | 29.88 | 4.89 |

For addition, the [clock speed change](README.md#what-changes-when-four-other-cores-get-busy)
from 4.7 to 4.4 GHz would account for 7.58 ms of the 8.17 ms at fixed
cycles per input. For π it would account for 8.80 ms of 15.60 ms.
The [independent-process control](independent.csv) reproduced a slowdown
even with no R state shared between the cores. These are estimates.
Clock readings were taken after calls in a separate experiment.

The π and bootstrap maps and the list loop had no requests to the
session. The addition loop had five, to evaluate the shared argument.
No measured map paused for a session collection or a native call.
Even eliminating all the idle time in the π map at unchanged CPU cost
would improve scaling from 4.43× to 4.46×.

## Why is the list loop slower even on one worker?

```r
allocate <- compiler::cmpfun(function(n) {
    s <- 0
    for (i in seq_len(n)) {
        z <- list(i, i + 1L)
        s <- s + z[[1L]] + z[[2L]]
    }
    s
})
```

Two functions that resolve names accounted for 30.5% of the 29,815
[worker CPU samples](list-samples.csv) at five workers. In a shorter
[Callgrind run](list-instructions.csv) with 60 inputs of 1,024 iterations,
one worker executed 184.57 million instructions against 132.61 million
in the session. Of the 51.96 million extra instructions,
[`R_live_read_binding` and `R_live_lookup`](list-changes.csv) accounted
for 41.94 million and 9.23 million. The difference in `Rf_allocVector3`
was 0.68 million. The counts include the caller.

The compiler emits a guard for `list()` so a different function of that
name can take effect. Each iteration resolves the visible function,
checks the current base binding and gets the builtin for the call.
That makes three reads. Only the first searches the parent chain.
All three run on the worker.

We [varied the search distance](bindings.csv) by running the **same
compiled closure** with and without a binding for `list` in the global
environment. In both cases `list` resolved to the identical primitive.
In the shorter search the first read found it immediately. Each map performed
2,949,305 operations counted by `thread_info()$requests`. None required
the session.

| 60 inputs × 16,384 iterations | Session | One worker | Five workers |
| --- | ---: | ---: | ---: |
| Ordinary search | 166.85 | 223.66 | 50.64 |
| Same primitive in the first shared environment | 174.09 | 183.97 | 41.60 |
| Call a local alias instead | 223.93 | 211.68 | 47.95 |

The shorter search saved 18% at five workers and 17.7% on one worker.
It won all 18 paired comparisons in each case. Changing the R code to
assign `make <- list` once and call `make()` reduced the number of
shared operations to 245. It also changed the bytecode to a general
function call and gave a smaller improvement. The experiment isolates a
cost in the worker interpreter. It does not require a lookup cache or
a change to how names are resolved.

A [follow-up experiment](lookup.md) made both interpreters walk the
frames. In a separate build that used R's base lookup shortcut on
workers, running the serial baseline first changed the speed of a
later map. We then [let either interpreter record the binding
location](shared-lookup.md) and measured both orders again.

## Do the smaller heaps still help?

In a [paired comparison](sustained-pairs.csv) the two
[earlier collection thresholds](heaps.md) reduced five-worker time for
300 π calls from 145.80 to 139.83 ms. They helped in all 12 pairs.
Returning all 60 vectors took 28.71 ms instead of 29.88 ms. For the
20,000-resample case the medians were 88.18 and 88.43 ms. The improvement
for 2,000 resamples did not persist at ten times the size. In particular,
the one-worker time for 20,000 resamples rose from 401.09 to 425.17 ms.
Comparing only against that slower baseline would overstate the benefit.

## Measurement details

Each build ran in four fresh sessions, alternating which build ran
first. We rotated the three modes through three measured rounds after a
warmup. Each speedup divides medians. We called `gc()` before timing
each map and checked every returned value against the session afterwards.
The measurements use [the same host and CPU clocks](README.md#how-to-read-the-comparisons)
as the shorter maps. Each CPU column includes work during startup and
cleanup. The comparison with one worker includes any difference between
a single nested `lapply()` and five direct input loops.

The compiled addition loop had 60 inputs of 524,288 iterations each.
Each π call drew two vectors of 50,000 uniforms. The last case returned
the vector of squared radii for each call, 24 MB of results in total.
The list loop had 60 inputs of 65,536 iterations. Its CPU profiles used
two sampling runs. Callgrind 3.22.0 counted a smaller loop in three
fresh processes per mode. It reported a heap extension warning at startup
in all modes, including a control that only printed a number. We
[repeated the counts](list-mapped.csv) with `MALLOC_MMAP_THRESHOLD_=1`
to avoid the warning. The total difference changed from 51.96 million
to 51.76 million. Both lookup functions had exactly the same instruction
counts as before. All elapsed timings used the default allocator outside
Valgrind. The lookup comparison used six rounds in each of three sessions,
rotating the order of the variants.
