# First-borrow marking and atomic reference updates in R

For the π simulation at five workers, 60 futures went from 39.60 to
30.29 ms. The same calculation as a single map stayed near 32 ms.
A loop that repeatedly creates small lists took 7.4% longer in serial
R and 4.4% longer at five workers. Returning large lists improved
when the session stopped scanning the references a second time.

The [counter study](../2026-12-22-bb17e60372/README.md) explains why
the owner uses compare-and-swap. The owner can have an increment in
flight when a worker first marks the object shared. We recorded zero
failed updates in 171,280,067 attempts in the warmed examples. Even a
successful atomic update costs time. The [same-binary comparison](../2026-12-22-atomic-refcount/README.md#switching-atomic-updates-on-and-off-in-the-same-binary)
put that cost below 1% in the compiled addition and free-variable loops
and around 4–5% in the list allocation loop.

## Before and after the runtime changes

We compared the threaded fork at `cc33ee15e1` with `2005a248a3` on
the same machine. Both used the existing heap and scheduler. The new
build marks a borrowed value shared immediately and skips further
updates to its count. It also removes two scans for shared values,
one after reading and one when returning a result. These timings
include all the changes between builds and any differences in compiler
output.

[Changes in median elapsed time](summary.csv) compare the same workload
and width. Positive values mean the new build took longer.

| Workload | Serial | Map at 1 | 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| π, map | −3.2% | +0.3% | +0.2% | −0.7% | −0.1% | +0.2% | −0.1% |
| π, 60 futures | — | — | −2.0% | −12.4% | −14.6% | −19.7% | −23.5% |
| Bootstrap | +1.2% | +1.4% | −2.3% | −2.5% | −1.3% | −1.7% | −0.6% |
| Argument loop | −7.2% | −6.5% | −9.9% | −9.7% | −9.6% | −9.7% | −9.1% |
| Free variable | −2.2% | −2.2% | −3.7% | −0.8% | −0.5% | −0.8% | −0.9% |
| Uneven work | −7.0% | −6.5% | −9.5% | −9.2% | −9.2% | −9.4% | −9.3% |
| Tiny maps | +6.5% | +6.6% | +4.2% | +4.0% | +1.3% | +2.5% | +2.1% |
| List allocation | +7.4% | +8.5% | +2.3% | +4.3% | +4.3% | +4.3% | +4.4% |

- **Serial** runs `lapply()` in a fresh process with no worker pool.
- **Map at 1** runs `mtlapply()` with one thread. It runs in the caller.
- **1** runs a complete `lapply()` on one worker via
  `wait(background(lapply, ...))`. **2–5** run `mtlapply()`.
- **π, 60 futures** submits a future for every call at every width.

Each cell pools 30 samples from six fresh processes per build. The next
table gives milliseconds and counts how often the median of five samples
at width five was slower than the paired run of the earlier build.
The [summary](summary.csv) includes the smallest and largest change
across process pairs for every width.

| Workload | Serial before | Serial now | 5 before | 5 now | Slower pairs at 5 |
| --- | ---: | ---: | ---: | ---: | ---: |
| π, map | 148.324 | 143.554 | 32.014 | 31.977 | 2/6 |
| π, 60 futures | — | — | 39.601 | 30.295 | 0/6 |
| Bootstrap | 4.300 | 4.352 | 1.369 | 1.362 | 1/6 |
| Argument loop | 63.272 | 58.719 | 14.852 | 13.498 | 0/6 |
| Free variable | 230.972 | 225.947 | 36.662 | 36.343 | 0/6 |
| Uneven work | 66.358 | 61.734 | 15.577 | 14.127 | 0/6 |
| Tiny maps | 3.609 | 3.845 | 3.299 | 3.367 | 4/6 |
| List allocation | 186.011 | 199.827 | 49.545 | 51.706 | 6/6 |

Both the list slowdown and the π futures improvement appeared in
all six pairs at five workers. The bootstrap moved by 0.007 ms.
The argument loop got faster even in the serial case. The earlier
[same-binary measurements](../2026-12-22-atomic-refcount/README.md)
show little effect from the atomic instruction on that loop. We
cannot attribute its speedup to the instruction itself.

## Scaling in the new build

Each speedup divides the serial time shown by the time at that width.
The π workloads share one serial reference. The work stays fixed.
These ratios include task submission and retrieval.

| Workload | Serial ms | 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| π, map | 143.554 | 1.09× | 2.08× | 2.96× | 3.80× | 4.49× |
| π, 60 futures | 143.554 | 1.07× | 2.07× | 3.02× | 4.03× | 4.74× |
| Bootstrap | 4.352 | 0.74× | 1.52× | 2.13× | 2.73× | 3.20× |
| Argument loop | 58.719 | 0.96× | 1.85× | 2.71× | 3.56× | 4.35× |
| Free variable | 225.947 | 0.85× | 2.61× | 3.82× | 5.04× | 6.22× |
| Uneven work | 61.734 | 0.95× | 1.85× | 2.70× | 3.56× | 4.37× |
| Tiny maps | 3.845 | 0.54× | 0.93× | 1.11× | 1.18× | 1.14× |
| List allocation | 199.827 | 0.59× | 1.67× | 2.43× | 3.18× | 3.86× |

The free-variable example reaches 6.22× against serial `lapply()`.
The serial and parallel paths have different per-iteration costs.
The figure compares two ways of doing the work and cannot be read
as an estimate of physical core scaling.

## Other R workloads

These [smaller versions](../2026-12-22-atomic-refcount/split.R) of
the serial kernels use 60 equal calls. Changes compare the two threaded
builds as above, with four pairs of processes and five samples per
process.

| Workload | Serial | 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Arithmetic loop | +3.7% | −1.6% | −0.4% | −0.6% | +0.1% | −0.1% |
| Closures | +7.3% | +2.7% | +5.2% | +4.8% | +4.5% | +4.7% |
| Vector allocation in a loop | +5.2% | +2.2% | +1.3% | +0.7% | +1.0% | +2.3% |
| Vector arithmetic | +0.2% | −1.8% | −0.8% | −0.8% | −1.4% | −1.0% |
| Environment lookup | −0.5% | −2.7% | −2.8% | −2.9% | −2.6% | −2.7% |

## Isolating the return of large lists

[Five futures](lists.R) each return a list with 524,288 references to
the same vector. The table compares `bb17e60372` and `0989f693af`.
Both have atomic counts. The second build skips the session's second pass
over references already handled by the worker. [Thirty samples per
cell](lists.csv) include construction, submission and retrieval.

| Workers | Before ms | After ms | Change | Faster pairs |
| --- | ---: | ---: | ---: | ---: |
| 1 | 29.766 | 27.989 | −6.0% | 6/6 |
| 5 | 12.563 | 6.493 | −48.3% | 6/6 |

For a single such list, [Callgrind](../2026-12-22-bb17e60372/README.md#returning-a-result)
counted 10,097,048 session instructions before removing that pass and
135,506 afterwards. The worker still has to build the list and trace
its own result.

## Why the 60 futures got faster

We [put the old close and reopen calls back](publish.patch) under
a switch in a diagnostic build of `2005a248a3`. This changes only
what happens as each job's result becomes available. The same executable
ran the [π calculation](publish.R) with the switch on and off.
The worker can keep a read slot while the caller waits. Closing reads
forces the caller to wait for workers to release their slots. That
can delay looking up a binding in a job that is still running.

| Workers | Close ms | Open ms | Change | Faster pairs |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 138.119 | 135.389 | −2.0% | 5/6 |
| 2 | 79.858 | 69.618 | −12.8% | 6/6 |
| 3 | 56.201 | 47.621 | −15.3% | 6/6 |
| 4 | 44.988 | 35.864 | −20.3% | 6/6 |
| 5 | 39.460 | 30.426 | −22.9% | 6/6 |

The [300 samples](publish.csv) cover six pairs of processes and five
measurements per process at each width. The old behavior closed reads
181 times per 60 futures. Leaving the tables open on completion cut
this to 121. R counts each time it closes the tables, even if nobody waited.
Neither mode recorded a young or joint collection or a worker request
requiring session handling. At five workers this one change reproduced
most of the difference between builds.

To repeat, use a separate source tree at `2005a248a3`. Set `d` as
in the reproduction steps below. From the checkout with these results
run `patch -F0 -p1 -d "$DIAGNOSTIC_SRC" < "$d/publish.patch"`.
Build that tree with the same settings, then run
`bash "$d/publish.sh" "$DIAGNOSTIC/bin/Rscript"`. Our run recompiled
only `threads.c`, linked the diagnostic `libR.so` with the existing
objects and ran the matching `bin/exec/R`. The ordinary build has
no switch.

## Comparisons with stock R 4.6.2

Stock R here is `e85781e32c`. These [serial measurements](serial/serial-comparison.json)
use the full [serial workloads](../../baseline.R), with 14 warmed
samples in two processes per configuration. We ran stock, the fork
with no pool and the fork with four idle workers, then reversed the
order. All 210 results matched.

| Workload | Stock ms | No pool ms | Four idle ms | No pool vs stock |
| --- | ---: | ---: | ---: | ---: |
| Arithmetic loop | 308.0 | 328.0 | 326.0 | +6.5% |
| Closures | 269.0 | 315.0 | 318.0 | +17.1% |
| Vector allocation in a loop | 201.0 | 240.0 | 239.0 | +19.4% |
| Vector arithmetic | 226.5 | 232.0 | 228.5 | +2.4% |
| Environment lookup | 220.0 | 170.0 | 172.0 | −22.7% |

The [parallel comparison](parallel/) uses the longer loops in
[shared-benchmark.R](../../shared-benchmark.R). Each column shows
a median of five samples in milliseconds. Stock runs `lapply()`.
The one-thread map runs in the caller. The 345 samples also cover
futures, job submission, forced collection and large vectors.

| Workload | Stock ms | Map at 1 ms | Map at 2 ms | Map at 3 ms | Map at 4 ms | Map at 5 ms | 5 vs stock |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Argument loop | 164 | 145 | 80 | 54 | 40 | 33 | 4.97× |
| Free variable | 613 | 561 | 216 | 148 | 112 | 90 | 6.81× |
| List allocation | 176 | 205 | 119 | 82 | 63 | 52 | 3.38× |
| Tiny maps | 3 | 4 | 4 | 3 | 3 | 3 | 1.00× |

The stock comparisons include the earlier changes to the evaluator
and allocator. For example, the 19.4% serial gap for vector allocation
includes overhead already present before this change. The [earlier
same-binary experiment](../2026-12-22-atomic-refcount/README.md#the-earlier-serial-workloads)
measured 3.8% for switching those reference updates to atomic ones.

## When did workers have to stop for GC?

We ran [66,000 futures](collections.csv) across one to five workers,
without calling `gc()`. The list loop alone triggered 9,000 private
collections and no joint passes. With both the session and workers
allocating, the list loop still triggered 9,000 private collections.
The session also ran 135 young and 15 joint passes while jobs were
outstanding.

| Workload | Futures | Private | Young | Joint | Parked ms | Parked share |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| π | 9,000 | 0 | 0 | 0 | 0.00 | 0.00% |
| Bootstrap | 30,000 | 0 | 15 | 0 | 0.00 | 0.00% |
| List loop | 9,000 | 9,000 | 0 | 0 | 0.00 | 0.00% |
| List loop + session allocations | 9,000 | 9,000 | 135 | 15 | 207.59 | 0.79% |
| Returning 1 MiB per job | 9,000 | 0 | 0 | 1 | 1.13 | 0.06% |

[Each batch](collections.R) submitted 60 futures, or 200 for the
bootstrap. We ran 10 consecutive batches after one warmup, in three
fresh processes per workload and width. Each result matched
`lapply()`. In the list loop the worker builds 16,384 two-element
lists and returns a number. In the next row, the caller also allocates
and discards 60 integer vectors of 1 MiB each while the jobs are
outstanding. In the last row each job returns a new 1 MiB vector.

At **five workers** the list loop with caller allocations made 1,800
private collections, 27 young passes and three joint passes. Those
three passes held workers for 12.1 to 14.0 ms each, or 39.46 ms
in 2,608 ms of batch time (1.51%). The separate benchmark that
explicitly calls `gc()` with five active readers held them for a
median of 14.95 ms. That forced case is outside this table.

- **Private** sums each future's local collections. It excludes
  the worker's final scan of its result.
- **Young** and **joint** count session passes while jobs were
  outstanding. A young pass closes shared table reads. Workers can
  continue local computation. A joint pass also traces worker stacks.
  One collection can involve several passes.
- **Parked share** divides total `gc_pause_seconds` by total time
  between submission and retrieval, including the caller's own work
  in the fourth row. It excludes time spent reaching checkpoints,
  waiting for shared table reads and collecting between batches.
  These runs recorded no native pauses or promotions.

[The collector's rules](../../../../doc/native-thread-effects.md#which-collections-pause-other-interpreters)
explain why pressure on a worker's private pages can stay local.
This study covers independent R computations. More writes to shared
state, different object lifetimes or native calls could change the
frequency of joint collection.

## Reproduction

The host ran Ubuntu 24.04.5 x86-64 on a six-core Intel Core i7-8700K.
We used CPUs 0–5, one per physical core. The builds used GCC 13.3,
`-g -O2`, the bundled BLAS and the [same configure options](../2026-12-22-atomic-refcount/build.sh).
The [validation report](validation.md) covers separate builds,
the Ubuntu installer and stock-built package tests.

Run from the repository root with absolute build directories. Set
`OLD` to `cc33ee15e1`, `NEW` to `2005a248a3`, `STOCK` to `e85781e32c`,
`SCAN` to `bb17e60372` and `ADOPT` to `0989f693af`.

```sh
export TZ=UTC OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
t=tests/native-thread
e=$t/evidence
d=$e/2026-12-22-2005a248a3
out=$(mktemp -d)
"$NEW/bin/Rscript" --vanilla "$e/2026-12-22-bb17e60372/compare.R" "$OLD" "$NEW" "$out"
"$NEW/bin/Rscript" --vanilla "$d/summary.R" "$out"
bash "$d/lists.sh" "$SCAN" "$ADOPT" > "$out/lists.csv"
taskset -c 0-5 python3 "$t/run-serial-comparison.py" "$STOCK/bin/Rscript" \
    "$NEW/bin/Rscript" --idle-workers 4 --output "$out/serial"
taskset -c 0-5 python3 "$t/run-shared.py" "$STOCK/bin/Rscript" \
    "$NEW/bin/Rscript" "$out/parallel"
bash "$d/collections.sh" "$NEW/bin/Rscript" > "$out/collections.csv"
```

The [paired runner](../2026-12-22-bb17e60372/compare.R) alternates
the order of builds and widths. It checks the serialized answers
of the [examples](examples.csv) across processes and the results of
the [small kernels](split.csv) across builds and widths. The timed
examples use one warmup and a full collection before each sample,
outside the timer. The separate automatic collection study never
calls `gc()`. The [serial CSVs](serial/) contain the rows from each
log before the session details.
