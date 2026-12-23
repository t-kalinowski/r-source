# Shared heap and local collection in R 4.6.2

Workers made **180,000 local collections** in 66,000 futures.
The session made **15 joint collections** during those batches.
At five workers, keeping 4,096 integer results live took 71 MiB of
process memory, down from 221 MiB. The warmed workers needed no
new small-object pages in the median batch. This report covers
`af6c8ed70b` on Linux x86-64.

[Runtime design](../../../../doc/native-threads.md#one-heap-and-local-collection) ·
[Package and memory checks](validation.md) ·
[First shared build](../2026-12-22-6a0df430f3/README.md)

## When did GC pause all workers?

The [automatic GC test](../2026-12-22-6a0df430f3/collections.R)
ran 750 batches without calling `gc()`. It recorded the following
totals over **66,000 futures at widths one through five**.

| Workload | Futures | Private | Young | Joint | Parked ms | Parked share |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| π | 9,000 | 0 | 0 | 0 | 0.00 | 0.00% |
| Bootstrap | 30,000 | 0 | 0 | 0 | 0.00 | 0.00% |
| List loop | 9,000 | 90,000 | 0 | 0 | 0.00 | 0.00% |
| List loop + session allocations | 9,000 | 90,000 | 135 | 15 | 203.52 | 1.13% |
| Returning 1 MiB per job | 9,000 | 0 | 0 | 0 | 0.00 | 0.00% |

Workers collect their own temporary allocations. The session can
collect its young objects while workers compute, briefly blocking
reads of shared tables. A joint collection parks workers and traces
their roots. The session counts cover passes while jobs were
outstanding. Parked time excludes the time to close shared tables and
reach a checkpoint. A young collection can still delay a lookup.
Local collections can overlap, so summing their durations would
overstate elapsed time.

Joint pauses accounted for **203.52 ms of 46.99 seconds** of combined
batch time, or **0.43%**. All 15 happened while the caller was also
allocating. In that workload at five workers, joint pauses took 2.22%
of elapsed time. No jobs in the study switched to exclusive execution.
These proportions depend on the allocation mix and object lifetimes.

<details>
<summary>At five workers alone</summary>

| Workload | Futures | Private | Young | Joint | Parked ms | Parked share |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| π | 1,800 | 0 | 0 | 0 | 0.00 | 0.00% |
| Bootstrap | 6,000 | 0 | 0 | 0 | 0.00 | 0.00% |
| List loop | 1,800 | 18,000 | 0 | 0 | 0.00 | 0.00% |
| List loop + session allocations | 1,800 | 18,000 | 27 | 3 | 41.21 | 2.22% |
| Returning 1 MiB per job | 1,800 | 0 | 0 | 0 | 0.00 | 0.00% |

Each row includes 30 batches. A batch submitted 60 jobs, or 200 for
the bootstrap. The fourth workload adds 60 MiB of allocations on the
caller per batch. The last returns 60 separate 1 MiB integer vectors.

</details>

## Speedup over stock R

The numbered columns divide the median stock `lapply()` time by the
median time at each worker count. Each timing uses 30 warmed samples.
The last column compares elapsed time at five workers with the
previous fork at `2005a248a3`. A negative change means less time.

| Workload | Stock ms | 1 | 2 | 3 | 4 | 5 | 5 workers, ms | 5 vs prior |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| π, map | 136.66 | 1.00× | 1.96× | 2.81× | 3.61× | 4.27× | 31.97 | +0.2% |
| π, 60 futures | 136.66 | 1.01× | 1.97× | 2.87× | 3.80× | 4.48× | 30.52 | +1.3% |
| Bootstrap | 3.86 | 0.72× | 1.34× | 1.88× | 2.41× | 2.80× | 1.38 | +0.8% |
| Argument loop | 65.58 | 1.07× | 2.06× | 3.01× | 3.97× | 4.86× | 13.49 | +0.2% |
| Free variable | 245.79 | 1.61× | 3.12× | 4.57× | 6.02× | 7.41× | 33.15 | −8.6% |
| Uneven work | 68.79 | 1.06× | 2.04× | 3.01× | 3.96× | 4.86× | 14.16 | +0.2% |
| Tiny maps | 3.10 | 0.48× | 0.77× | 0.90× | 0.99× | 0.95× | 3.25 | −1.4% |
| List allocation | 172.54 | 0.74× | 1.43× | 2.11× | 2.64× | 3.26× | 52.98 | +2.5% |

At five workers the argument loop and uneven map both ran 4.86×
as fast as stock R. The free-variable ratio of 7.41× includes
a cheaper lookup path. One worker already ran 1.61× as fast as stock,
and five workers ran 4.60× as fast as one. The tiny maps still took
longer than in stock R.

Compared with the previous fork, one worker took 42.1% less time
for free variables and 30.8% less for the list loop. At width five,
free variables took 8.6% less and the list loop took 2.5% more.
The list loop was slower in all six five-worker process pairs.

The [examples](../../../../doc/native-threads-site/compare.R) simulate
three million points, resample 272 waiting times 200 times or run
60 loops of 52,428 additions. The uneven case adds 1,140 short calls.
The tiny case repeats 40 maps over 200 integers. The [list loop](../../shared-benchmark.R)
creates and indexes 16,384 temporary lists per input.

<details>
<summary>How much faster was the pool than one real worker?</summary>

| Workload | 1 worker, ms | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: |
| π, map | 137.186 | 1.97× | 2.82× | 3.63× | 4.29× |
| π, 60 futures | 134.851 | 1.94× | 2.83× | 3.75× | 4.42× |
| Bootstrap | 5.389 | 1.87× | 2.63× | 3.36× | 3.90× |
| Argument loop | 61.291 | 1.92× | 2.82× | 3.71× | 4.54× |
| Free variable | 152.568 | 1.94× | 2.84× | 3.74× | 4.60× |
| Uneven work | 64.636 | 1.92× | 2.82× | 3.72× | 4.56× |
| Tiny maps | 6.508 | 1.62× | 1.89× | 2.08× | 2.00× |
| List allocation | 233.009 | 1.94× | 2.85× | 3.57× | 4.40× |

At width one, `mtlapply()` runs in the caller. To measure a real
worker, the map rows here and above use `wait(background(lapply, ...))`
at width one and `mtlapply()` at widths two to five. The π futures
row submits 60 separate futures at every width. Submission and
retrieval are inside the timer. The [map-only experiment](../2026-12-22-6a0df430f3/paths.md)
also measured the same map machinery at all widths.

</details>

<details>
<summary>Changes in elapsed time from the preceding fork</summary>

“Serial” runs `lapply()` before creating a pool. “Map at 1” runs
`mtlapply()` on the caller. The [paired summary](summary.csv)
also gives the range across process pairs.

| Workload | Serial | Map at 1 | 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| π, map | −0.5% | +0.5% | +4.1% | +1.0% | +0.5% | +0.5% | +0.2% |
| π, 60 futures | — | — | +0.6% | −0.2% | +0.9% | +1.0% | +1.3% |
| Bootstrap | −0.7% | −0.4% | −8.6% | +0.4% | +0.3% | +0.5% | +0.8% |
| Argument loop | −0.2% | −0.8% | +0.5% | +0.4% | +0.8% | +0.4% | +0.2% |
| Free variable | +0.4% | +0.2% | −42.1% | −9.2% | −8.8% | −9.0% | −8.6% |
| Uneven work | −0.4% | −0.4% | +0.1% | +0.6% | +0.4% | +0.2% | +0.2% |
| Tiny maps | −0.2% | −0.3% | −8.4% | −2.5% | −0.8% | −3.4% | −1.4% |
| List allocation | −0.6% | −0.8% | −30.8% | +0.4% | −0.3% | +3.7% | +2.5% |

The [shorter kernels](../2026-12-22-atomic-refcount/split.R) each use
60 equal inputs, four paired processes and five timed samples per
process. These changes use the same previous fork as the baseline.

| Workload | Serial | 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Arithmetic loop | +2.2% | −23.0% | +0.4% | −0.3% | +4.1% | −1.5% |
| Closures | −1.3% | −21.1% | −5.7% | −4.9% | −3.1% | −4.3% |
| Vector allocation in a loop | +2.0% | −15.2% | +2.5% | +2.5% | +4.5% | +3.0% |
| Vector arithmetic | −1.2% | +6.6% | −0.1% | +0.3% | +0.4% | +0.6% |
| Environment lookup | +0.3% | −1.0% | −1.2% | −1.4% | −1.2% | −1.8% |

</details>

## Storage across calls

Each worker keeps an allocation area inside R's heap. On return it
traces the result, separates the reachable slots from its free storage
and passes those slots to the session in lists by size class. Their
addresses stay the same. A subsequent job can use other slots on the
same page. A full collection can reclaim slots from dead results.

These [batches](../2026-12-22-6a0df430f3/pages.R) kept every result
until the end. The table gives medians over 20 warmed batches at
five workers. Pages are new 8 KiB small-object pages requested by
workers. RSS covers the entire process. The previous allocator includes
the new page counter at `aa9ed9d3a2`.

| Workload | Jobs | Pages before | Pages now | Before ms | Now ms | Time change | RSS before MiB | RSS now MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| One integer | 4,096 | 4,096 | 0 | 37.57 | 31.54 | −16.1% | 221.4 | 70.6 |
| Closure | 1,024 | 1,024 | 0.5 | 9.49 | 8.31 | −12.5% | 107.1 | 70.6 |
| Large list | 10 | 2,310 | 2,310 | 5.83 | 5.87 | +0.7% | 177.5 | 174.6 |
| Temporary lists | 60 | 20,940 | 0 | 82.22 | 56.87 | −30.8% | 112.8 | 75.5 |

Zero new pages means the workers already had enough slots. A list of
32,768 separate integers keeps most of its slots live. The temporary
list case returns just a number. The [threshold experiment](../2026-12-22-6a0df430f3/sizing.md)
explains why local collection initially starts at 8,192 cells.

<details>
<summary>Large lists that reference the same object repeatedly</summary>

This [test](../2026-12-22-2005a248a3/lists.R) returns five lists of
524,288 references each to one input vector. The last column counts
pairs in which the new runtime took less time.

| Workers | Before ms | After ms | Change | Faster pairs |
| --- | ---: | ---: | ---: | ---: |
| 1 | 28.460 | 29.622 | +4.1% | 0/6 |
| 5 | 6.616 | 6.821 | +3.1% | 0/6 |

</details>

### Temporary vectors

The [first shared build](../2026-12-22-6a0df430f3/README.md#serial-r-and-short-calls)
took 11.44 ms for the 20,000-element vector arithmetic test on five
workers. The final build took 8.20 ms against 8.15 ms for the previous
allocator in this run. One worker still took 6.6% longer than before.
The [vector measurements](vectors.md) separate the effect of earlier
allocations, minor page faults and glibc's trimming policy. Each worker
can now keep 1 MiB of freed vector storage in addition to 1 MiB of empty
small-object pages. Live results and the system allocator can retain
more memory.

## Why direct reads matter for futures

The [lookup experiment](../2026-12-22-6a0df430f3/paths.md) found
that one future was reading the clock twice and setting up a request
record even when the worker already had permission to read a binding.
Both futures and maps now use the direct path. `thread_info(job)`
still counts all requests. `timed_requests` counts the ones included
in `request_seconds`. The first timed request can acquire permission
and complete on the worker.

These are separate five-sample runs of the [longer loops](../../shared-benchmark.R).
The first shared build was `6a0df430f3`. Request counts are medians
in the final build, summed over the 60 jobs in each batch.

| 60 futures | Workers | First shared ms | Now ms | Requests | Timed | Sent to session |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Argument | 1 | 156 | 156 | 120 | 61 | 0 |
| Argument | 5 | 35 | 34 | 120 | 69 | 0 |
| Free variable | 1 | 654 | 383 | 7,864,440 | 7,472 | 0 |
| Free variable | 5 | 148 | 85 | 7,864,440 | 24,596 | 0 |
| List loop | 1 | 343 | 235 | 2,949,240 | 5,591 | 0 |
| List loop | 5 | 78 | 55 | 2,949,240 | 22,204 | 0 |

For the five-worker free-variable batch, only 0.31% of requests
took the timed path. No requests went to the session. The usual
session wait allows a worker to retain read permission across lookups.

### What if the caller also computes?

In this build, a worker gives up read permission between lookups while
the session runs R. The [active caller test](busy.R) measures one
compiled future doing 2,097,152 additions. The session either calls
`wait()` immediately or repeatedly sums a preallocated vector while
checking `resolved()`. The table gives medians of five warmed samples
in each of four processes, reversing order between samples.

| Loop | Session | Elapsed ms | Requests | Timed | Session requests | Table updates |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Argument | Wait | 40.70 | 2 | 1 | 0 | 1 |
| Argument | Sum vector | 41.69 | 2 | 2 | 0 | 1 |
| Free variable | Wait | 103.14 | 2,097,154 | 19 | 0 | 1 |
| Free variable | Sum vector | 199.02 | 2,097,154 | 2,097,154 | 0 | 1 |

No local, young or joint collections occurred during the measured
calls. The caller closed the shared tables once in either case.
With a busy caller, the worker still set up and timed a request for
every free-variable read. It did the actual reads itself. This extra
work nearly doubled the elapsed time of the free-variable loop.

To repeat the [measurements](busy.csv), run
`taskset -c 0-5 "$BUILD/bin/Rscript" --vanilla "$d/busy.R" 1` for
blocks 1 through 4 with `d` set to the directory of this report.

## Serial overhead

These [serial cases](../../baseline.R) use 14 samples per cell, in
two processes with reversed run order. The last column compares
threaded R before a pool exists with stock R.

| Workload | Stock ms | No pool ms | Four idle ms | No pool vs stock |
| --- | ---: | ---: | ---: | ---: |
| Arithmetic loop | 309.0 | 331.0 | 341.0 | +7.1% |
| Closures | 264.0 | 311.5 | 312.5 | +18.0% |
| Vector allocation in a loop | 205.5 | 244.5 | 247.0 | +19.0% |
| Vector arithmetic | 226.0 | 224.5 | 224.5 | −0.7% |
| Environment lookup | 223.5 | 172.5 | 171.5 | −22.8% |

Relative to stock, serial closures and repeated allocation still took
18–19% longer. Serial vector arithmetic was within 1% of stock and
environment lookup took 22.8% less time. In the paired examples,
serial elapsed times changed by less than 1% from the previous
threaded fork.

<details>
<summary>Bootstrap components and coordination</summary>

The [component benchmark](../../bootstrap-benchmark.R) runs 200 calls
per sample. Each median covers seven samples. Serial uses the fork
with no pool. The components are independent workloads.

| Case | Serial | Map at 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Identity | 0.110 | 0.116 | 0.234 | 0.243 | 0.206 | 0.234 |
| Seed | 0.481 | 0.500 | 0.474 | 0.376 | 0.322 | 0.334 |
| Seed + sample | 3.546 | 3.675 | 2.318 | 1.712 | 1.324 | 1.156 |
| Mean | 0.792 | 0.781 | 0.731 | 0.551 | 0.460 | 0.452 |
| Mean default | 0.499 | 0.509 | 0.483 | 0.392 | 0.337 | 0.351 |
| Bootstrap | 4.357 | 4.459 | 2.911 | 2.081 | 1.659 | 1.410 |
| Bootstrap default | 3.989 | 4.114 | 2.595 | 1.869 | 1.469 | 1.274 |

The component runs reported no session requests, joint GC pauses or
exclusive native pauses. Even returning all inputs unchanged took
0.23 ms at five workers. At that width the complete bootstrap took
1.41 ms and the seed and sampling workload took 1.16 ms. These
measurements include dispatch, so the rows do not add together.

</details>

## Reproduce the measurements

All builds used GCC 13.3, `-g -O2`, the bundled BLAS and the
[same configure options](../2026-12-22-atomic-refcount/build.sh).
We ran on Ubuntu 24.04.5 x86-64 with CPUs 0–5, one hardware thread
per core on an Intel Core i7-8700K. BLAS and OpenMP used one thread.

| R home | Revision | Role |
| --- | --- | --- |
| `STOCK` | `e85781e32c` | Stock R 4.6.2 |
| `BEFORE` | `2005a248a3` | Previous fork |
| `COUNTED` | `aa9ed9d3a2` | Previous allocator with GC counters |
| `FIRST` | `6a0df430f3` | First shared heap |
| `BUILD` | `af6c8ed70b` | Shared heap with vector reuse and direct future reads |

Set those variables to absolute paths, then run from the repository root.

```sh
base=tests/native-thread/evidence
out=$(mktemp -d)
bash "$base/2026-12-22-6a0df430f3/run.sh" "$STOCK" "$BEFORE" "$COUNTED" "$BUILD" "$out"
bash "$base/2026-12-23-af6c8ed70b/vectors.sh" "$BEFORE" "$FIRST" "$BUILD" > "$out/vectors.csv"
```

The [paired runner](../2026-12-22-bb17e60372/compare.R) alternates
build and width order between rounds. Three stock processes run before
the paired examples and three afterwards. Each [example](../2026-12-22-atomic-refcount/measure.R)
has a warmup and an explicit full collection outside the timer before each
sample. The separate automatic GC study omits those collections.
All builds produced identical serialized reference answers with SHA-256
`764e66380e01c207d019826db7f6a873cf40825bb73f47c1345c7a902c44f3db`.

Raw measurements include [stock](stock.csv), [examples](examples.csv),
[short kernels](split.csv), [list returns](lists.csv), [page reuse](pages.csv),
[automatic GC](collections.csv), [vectors](vectors.csv), [bootstrap](bootstrap.csv),
[serial](serial/) and [parallel](parallel/). The serial CSVs contain
the rows before the `# Session` section in each log.
