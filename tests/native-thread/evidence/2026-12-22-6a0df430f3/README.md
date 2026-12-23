# One heap with local allocation and collection

The shared heap reduced the amount of storage the workers had to
request even when the caller kept every result. In a warmed batch of
4,096 integer results at five workers, the median count of fresh
pages fell from 4,096 to zero. Process RSS fell from 216 to 71 MiB.
The elapsed time for the argument loop stayed within 1% of the previous
fork at all widths. A vector arithmetic test took 41% longer at five
workers. This report covers the first shared heap build, `6a0df430f3`.

[How the collector works](../../../../doc/native-thread-effects.md#which-collections-pause-other-interpreters) ·
[Choosing the threshold](sizing.md) · [Validation and package replay](validation.md) ·
[Interactive guide](../../../../doc/native-threads-guide/README.md)

## Scaling against stock R

Speedup divides the stock `lapply()` time by elapsed time in the new
build, including submission and retrieval. The last column compares
elapsed time at five workers against the previous fork. A negative
change means the new build finished sooner.

| Workload | Stock ms | 1 | 2 | 3 | 4 | 5 | 5 ms | 5 vs prior |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| π, map | 136.41 | 0.99× | 1.96× | 2.81× | 3.62× | 4.27× | 31.97 | +0.3% |
| π, 60 futures | 136.41 | 1.01× | 1.96× | 2.86× | 3.81× | 4.52× | 30.19 | −0.2% |
| Bootstrap | 3.85 | 0.66× | 1.33× | 1.89× | 2.40× | 2.80× | 1.38 | +0.1% |
| Argument loop | 65.67 | 1.07× | 2.06× | 3.02× | 3.98× | 4.88× | 13.46 | +0.1% |
| Free variable | 245.67 | 0.94× | 3.14× | 4.62× | 6.09× | 7.48× | 32.85 | −9.7% |
| Uneven work | 68.91 | 1.06× | 2.06× | 3.02× | 3.99× | 4.87× | 14.15 | +0.1% |
| Tiny maps | 3.10 | 0.45× | 0.77× | 0.92× | 1.00× | 0.99× | 3.14 | −7.3% |
| List allocation | 171.55 | 0.51× | 1.44× | 2.13× | 2.66× | 3.26× | 52.68 | +1.8% |

At **one worker**, the map rows use `wait(background(lapply, ...))` so
the work actually runs on a worker. Ordinary `mtlapply()` with width
one stays on the caller. At **two to five**, the map rows use
`mtlapply()`. The second π row submits 60 separate futures at every
width. Both π rows use the same stock reference.

The five-worker argument loop and uneven map finished in about a
fifth of the stock time. The bootstrap took 1.38 ms, down from 3.85 ms.
The tiny maps took about as long as in stock R. The free-variable
result of 7.48× combines differences in how much work the interpreters
do per lookup with the effect of running on several cores. With the
[same map path at every width](paths.md), the ratio of the one-worker
to five-worker times was 4.60×.

The [example functions](../../../../doc/native-threads-site/compare.R)
simulate three million points, resample the 272 waiting times in
`faithful` 200 times, or run 60 compiled loops of 52,428 additions.
The uneven case adds 1,140 short calls. The tiny case repeats 40
maps over 200 integers. The [list allocation loop](../../shared-benchmark.R)
creates and reads 16,384 temporary lists in each of 60 calls.

<details>
<summary>How much of the scaling comes from adding workers?</summary>

The table divides elapsed time on **one real worker** by elapsed
time at each wider setting. This isolates the difference between
using one worker and using the pool from the difference between
stock and threaded R. Submission also changes for the map rows.

| Workload | 1 ms | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: |
| π, map | 137.254 | 1.98× | 2.82× | 3.64× | 4.29× |
| π, 60 futures | 135.213 | 1.95× | 2.84× | 3.77× | 4.48× |
| Bootstrap | 5.833 | 2.02× | 2.85× | 3.63× | 4.24× |
| Argument loop | 61.372 | 1.93× | 2.82× | 3.72× | 4.56× |
| Free variable | 261.647 | 3.35× | 4.92× | 6.48× | 7.96× |
| Uneven work | 64.742 | 1.94× | 2.83× | 3.74× | 4.58× |
| Tiny maps | 6.897 | 1.72× | 2.05× | 2.24× | 2.20× |
| List allocation | 338.169 | 2.84× | 4.19× | 5.25× | 6.42× |

</details>

## What changed from the previous fork?

The two threaded builds share an evaluator, scheduler and reference
count policy. The new allocator keeps a local area per pool thread
across calls. The worker traces objects reachable from a result and
detaches their slots. The session links each group of slots of the
same size into a shared generation. An active worker can allocate
beside objects returned by its earlier calls.

Median milliseconds and the number of paired processes where the
new build took longer at five workers are below. Each timing uses
six processes and five warmed samples per process.

| Workload | Serial before | Serial now | 5 before | 5 now | Slower pairs at 5 |
| --- | ---: | ---: | ---: | ---: | ---: |
| π, map | 143.303 | 142.914 | 31.863 | 31.973 | 5/6 |
| π, 60 futures | — | — | 30.249 | 30.190 | 2/6 |
| Bootstrap | 4.407 | 4.364 | 1.376 | 1.377 | 3/6 |
| Argument loop | 58.951 | 58.704 | 13.443 | 13.456 | 3/6 |
| Free variable | 225.007 | 226.569 | 36.381 | 32.852 | 0/6 |
| Uneven work | 61.833 | 61.806 | 14.135 | 14.150 | 3/6 |
| Tiny maps | 3.872 | 3.827 | 3.389 | 3.142 | 0/6 |
| List allocation | 199.608 | 193.342 | 51.743 | 52.681 | 5/6 |

<details>
<summary>All changes in elapsed time by width</summary>

“Serial” runs `lapply()` with no pool. “Map at 1” uses `mtlapply()`
on the caller. Each percentage compares the medians within a workload
and width. Small changes can reflect machine and compiler variation.
The [summary](summary.csv) includes the range of changes across pairs.

| Workload | Serial | Map at 1 | 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| π, map | −0.3% | +0.8% | +3.5% | +0.6% | +0.7% | −0.1% | +0.3% |
| π, 60 futures | — | — | +0.9% | −0.1% | +0.2% | +0.3% | −0.2% |
| Bootstrap | −1.0% | −0.5% | −1.3% | −0.7% | +0.1% | +0.7% | +0.1% |
| Argument loop | −0.4% | −0.5% | +0.6% | +0.2% | +0.2% | −0.1% | +0.1% |
| Free variable | +0.7% | +0.5% | −1.4% | −9.8% | −10.0% | −10.0% | −9.7% |
| Uneven work | 0.0% | −0.5% | +0.2% | −0.1% | −0.1% | −0.3% | +0.1% |
| Tiny maps | −1.2% | −0.4% | −2.6% | −2.8% | −3.1% | −4.0% | −7.3% |
| List allocation | −3.1% | −2.7% | +0.1% | −0.7% | −1.8% | +2.5% | +1.8% |

The [shorter kernels](../2026-12-22-atomic-refcount/split.R) use 60
equal inputs, four paired processes and five samples. These changes
also compare the current fork with its predecessor.

| Workload | Serial | 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Arithmetic loop | +0.9% | +1.4% | −1.4% | −2.0% | −2.3% | −3.6% |
| Closures | −1.4% | −0.7% | −4.0% | −4.7% | −3.2% | −3.4% |
| Vector allocation in a loop | +1.7% | +5.4% | +2.3% | +0.9% | +5.0% | +2.1% |
| Vector arithmetic | −4.5% | +5.4% | +15.7% | +26.0% | +24.6% | +40.6% |
| Environment lookup | +1.6% | +1.1% | +1.8% | +1.0% | +1.0% | +0.1% |

</details>

## Reusing small allocations

Each entry gives fresh 8 KiB pages per batch **before → now**. Every
future and result stays live throughout the measurement. A zero means
the worker already had enough slots. Separate large vector allocations
are excluded.

| Workload | 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: |
| One integer | 4,096 → 0 | 4,096 → 0.5 | 4,096 → 0.5 | 4,096 → 0 | 4,096 → 0 |
| Closure | 1,024 → 0 | 1,024 → 1 | 1,024 → 1 | 1,024 → 0.5 | 1,024 → 1 |
| Large list | 2,310 → 2,308 | 2,310 → 2,308 | 2,310 → 2,310 | 2,310 → 2,310 | 2,310 → 2,310 |
| Temporary lists | 20,940 → 0 | 20,940 → 0 | 20,940 → 0 | 20,940 → 0 | 20,940 → 0 |

The workers returned an integer, a closure or a list of 32,768
integers per job. In the last case the workers built temporary lists
and returned only a number. The large list case retains almost all
its cells. The other three cases leave slots that later calls can use.
Fractional page counts are medians of an even number of batches.

The [page study](pages.R) ran a full collection before each batch
and verified the returned values after another full collection.
These are medians over 20 warmed batches from four processes at
five workers. RSS includes the entire process, measured just after
the timed section. Bytes in live results and resident pages are
different quantities.

| Workload | Jobs | Pages before | Pages now | Before ms | Now ms | Time change | RSS before MiB | RSS now MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| One integer | 4,096 | 4,096 | 0 | 37.38 | 32.24 | −13.8% | 215.6 | 70.6 |
| Closure | 1,024 | 1,024 | 1 | 9.49 | 8.37 | −11.7% | 107.3 | 70.7 |
| Large list | 10 | 2,310 | 2,310 | 5.77 | 5.77 | −0.1% | 177.6 | 174.6 |
| Temporary lists | 60 | 20,940 | 0 | 82.51 | 79.16 | −4.1% | 112.8 | 75.4 |

<details>
<summary>First batch in each process at five workers</summary>

These medians include pool startup. There are four samples per cell.

| Workload | Jobs | Pages before | Pages now | Before ms | Now ms | Time change | RSS before MiB | RSS now MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| One integer | 4,096 | 4,101 | 37 | 53.08 | 33.67 | −36.6% | 140.1 | 70.1 |
| Closure | 1,024 | 1,024 | 32 | 11.92 | 9.95 | −16.5% | 85.6 | 70.1 |
| Large list | 10 | 2,315 | 2,315 | 8.73 | 8.47 | −3.0% | 110.6 | 110.5 |
| Temporary lists | 60 | 21,580 | 315 | 85.94 | 79.76 | −7.2% | 111.1 | 75.3 |

</details>

For a different kind of large list, the [list return test](../2026-12-22-2005a248a3/lists.R)
returns five lists of 524,288 references each to a single input vector.
The work and output stay the same across widths.

| Workers | Before ms | After ms | Change | Faster pairs |
| --- | ---: | ---: | ---: | ---: |
| 1 | 28.412 | 30.071 | +5.8% | 0/6 |
| 5 | 6.530 | 6.947 | +6.4% | 0/6 |

## How often did every worker stop?

The [automatic collection study](collections.R) ran 66,000 futures
without calling `gc()`. We ran ten consecutive timed batches after
one warmup, in three fresh processes for every workload and width.
The table sums all five widths.

| Workload | Futures | Private | Young | Joint | Parked ms | Parked share |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| π | 9,000 | 0 | 0 | 0 | 0.00 | 0.00% |
| Bootstrap | 30,000 | 0 | 0 | 0 | 0.00 | 0.00% |
| List loop | 9,000 | 90,000 | 0 | 0 | 0.00 | 0.00% |
| List loop + session allocations | 9,000 | 90,000 | 135 | 15 | 201.77 | 0.81% |
| Returning 1 MiB per job | 9,000 | 0 | 0 | 3 | 3.51 | 0.18% |

Across all jobs, 180,000 local collections took 91.7 ms summed over
workers. There were 18 joint passes, with 205.3 ms parked in 61,354 ms
of elapsed time (0.33%). Reaching the pauses took another 1.4 ms.
The list loop alone needed 90,000 local collections and no joint
passes. At five workers, when the caller also allocated, three joint
passes accounted for 1.71% of batch time. All these runs reported
zero native pauses and zero promotions. A separate test with an
explicit full collection and five active workers parked them for
a median of 14.24 ms.

At **five workers**, the same breakdown was as follows.

| Workload | Futures | Private | Young | Joint | Parked ms | Parked share |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| π | 1,800 | 0 | 0 | 0 | 0.00 | 0.00% |
| Bootstrap | 6,000 | 0 | 0 | 0 | 0.00 | 0.00% |
| List loop | 1,800 | 18,000 | 0 | 0 | 0.00 | 0.00% |
| List loop + session allocations | 1,800 | 18,000 | 27 | 3 | 41.45 | 1.71% |
| Returning 1 MiB per job | 1,800 | 0 | 0 | 1 | 1.23 | 0.49% |

- **Private** counts collections performed independently by workers.
  It excludes the final result scan. Private collection times from
  different threads can overlap.
- **Young** counts session passes that close shared tables to readers
  but let workers continue local computation.
- **Joint** counts passes that also trace parked workers. One collection
  can include multiple passes. The parked share divides the sum of
  `gc_pause_seconds` by elapsed time between submission and retrieval.
  It excludes time reaching checkpoints, blocking shared reads and
  collecting between batches.

The list loop returns a number. In the fourth row the caller also
allocates and discards 60 integer vectors of 1 MiB per batch. In
the last row each job returns a new 1 MiB integer vector.

## Serial R and short calls

The [longer serial cases](../../baseline.R) compare stock R to the new
fork before creating a pool and with four idle workers. Each cell
uses 14 samples from two processes. The second round reverses the
order of the three builds or settings.

| Workload | Stock ms | No pool ms | Four idle ms | No pool vs stock |
| --- | ---: | ---: | ---: | ---: |
| Arithmetic loop | 307.5 | 325.5 | 330.0 | +5.9% |
| Closures | 265.0 | 311.5 | 310.5 | +17.5% |
| Vector allocation in a loop | 202.5 | 239.5 | 242.0 | +18.3% |
| Vector arithmetic | 229.5 | 225.0 | 225.0 | −2.0% |
| Environment lookup | 222.0 | 173.0 | 174.0 | −22.1% |

The serial vector kernel took 2% less time than stock R. This is
a different test from the 60 smaller vector calls where the regression
grew with the worker count. In that test each call sums
`sin(x) * cos(x) + sqrt(x)` over 20,000 values. At five workers all
four pairs took longer with the new build. The pooled median rose
from 8.14 to 11.44 ms.

<details>
<summary>Bootstrap components in the new build</summary>

Each row times 200 calls, with seven samples per cell. Times are
medians in milliseconds. The cases run separately and do not add up
to the end-to-end time. This [benchmark](../../bootstrap-benchmark.R)
uses the caller for both the serial case and the width-one map.

| Case | Serial | Map at 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Identity | 0.110 | 0.116 | 0.237 | 0.221 | 0.209 | 0.243 |
| Seed | 0.484 | 0.522 | 0.477 | 0.417 | 0.328 | 0.328 |
| Seed + sample | 3.622 | 3.802 | 2.332 | 1.689 | 1.351 | 1.148 |
| Mean | 0.783 | 0.782 | 0.733 | 0.575 | 0.465 | 0.445 |
| Mean default | 0.510 | 0.511 | 0.497 | 0.403 | 0.342 | 0.338 |
| Bootstrap | 4.429 | 4.597 | 2.907 | 2.084 | 1.632 | 1.397 |
| Bootstrap default | 4.053 | 4.222 | 2.659 | 1.875 | 1.472 | 1.256 |

There were no requests sent to the session, joint GC pauses or native
pauses in these measurements. Returning the input unchanged took
0.24 ms at five workers and 0.11 ms in serial R. The short calls
leave little time to recover dispatch costs.

</details>

## Reproduce the measurements

This host ran Ubuntu 24.04.5 x86-64 on a six-core Intel Core i7-8700K.
The runs used CPUs 0–5, one per physical core. The four builds used
GCC 13.3, `-g -O2`, the bundled BLAS and the
[same configure options](../2026-12-22-atomic-refcount/build.sh).

| R home | Revision | Use |
| --- | --- | --- |
| `STOCK` | `e85781e32c` | Stock R 4.6.2 |
| `BEFORE` | `2005a248a3` | Previous threaded fork |
| `COUNTED` | `aa9ed9d3a2` | Previous allocator with page and collection counters |
| `BUILD` | `6a0df430f3` | Shared heap, runtime at `aef1953efd` |

Run the harness at `f2cf7e59d8` from the source root with the absolute paths
to the four build directories. Later revisions of `shared-benchmark.R` read
the new `timed_requests` counter, which this build predates. The
[runner](run.sh) puts the results in a fresh directory.

```sh
d=tests/native-thread/evidence/2026-12-22-6a0df430f3
out=$(mktemp -d)
bash "$d/run.sh" "$STOCK" "$BEFORE" "$COUNTED" "$BUILD" "$out"
```

The [paired runner](../2026-12-22-bb17e60372/compare.R) reverses the
order of builds and widths on alternate rounds. Three stock processes
run before these pairs and three afterwards. Each [timed example](../2026-12-22-atomic-refcount/measure.R)
has one warmup and a full collection before each sample, outside the
timer. Every answer matched the serial reference. The common serialized
answer file had SHA-256
`764e66380e01c207d019826db7f6a873cf40825bb73f47c1345c7a902c44f3db`.

Raw measurements include [stock](stock.csv), [paired examples](examples.csv),
[short kernels](split.csv), [list returns](lists.csv), [pages](pages.csv),
[automatic collection](collections.csv), [bootstrap](bootstrap.csv),
[serial](serial/) and [parallel](parallel/). The serial CSVs contain
the rows before the session details in each log. The parallel CSVs
feed the interactive guide's separate five-sample charts.
