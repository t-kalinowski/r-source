# Timing the homepage examples

The homepage, single-worker controls and bootstrap timings use
`c6c8fefdf3` on Ubuntu 24.04 x86-64, measured on 22 December 2026 UTC.
The Intel Core i7-8700K has six physical
cores and two hardware threads per core. The OS could schedule the
session and workers on CPUs 0 through 5, one per physical core. No
individual worker was pinned.

The [homepage driver](../../../../doc/native-threads-site/compare.R)
includes submission, scheduling, evaluation and collection. Each row
below uses the median of 15 observations after warmup, five from each
of three R sessions. Each timed result is checked against `lapply()`.
A width of zero in `run*.csv` identifies `lapply()` in the same build.
At one thread `mtlapply()` uses the caller and futures use one worker.

| Fixed input | `lapply()` ms | 1 | 2 | 3 | 4 | 5 | 5 threads ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Estimate π, 60 calls | 142.94 | 0.93× | 2.05× | 2.94× | 3.73× | 4.46× | 32.02 |
| Same work, 60 futures | 142.94 | 1.04× | 1.81× | 2.57× | 3.14× | 3.60× | 39.72 |
| Bootstrap 200 means | 5.11 | 0.96× | 1.83× | 2.59× | 3.24× | 3.87× | 1.32 |
| Add an argument | 73.33 | 1.00× | 2.13× | 3.10× | 4.07× | 5.02× | 14.61 |
| Look up a free variable | 245.77 | 1.00× | 2.67× | 3.93× | 5.18× | 6.38× | 38.53 |
| Long calls first | 77.57 | 1.00× | 2.14× | 3.12× | 4.11× | 5.04× | 15.39 |
| 40 maps of 200 increments | 4.74 | 1.00× | 1.14× | 1.31× | 1.44× | 1.38× | 3.43 |

Speedup is the serial median divided by the elapsed median, calculated
before rounding. The examples use `set.seed(i)` inside the function
to make the draws identical to serial R for each input. The fork also
assigns separate random streams by input when you seed once before
the map.

### What if I start with stock R?

The `stock*.csv` files contain a separate stock R 4.6.2 baseline from
Posit's distribution using the same inputs. The following times are
in milliseconds. The final column compares the five-worker map with
stock `lapply()`.

| Fixed input | Stock | Fork serial | Five workers | vs stock |
| --- | ---: | ---: | ---: | ---: |
| Estimate π, 60 calls | 136.42 | 142.94 | 32.02 | 4.26× |
| Bootstrap 200 means | 3.77 | 5.11 | 1.32 | 2.85× |
| Add an argument | 66.04 | 73.33 | 14.61 | 4.52× |
| Look up a free variable | 245.69 | 245.77 | 38.53 | 6.38× |
| Long calls first | 68.92 | 77.57 | 15.39 | 4.48× |
| 40 maps of 200 increments | 3.10 | 4.74 | 3.43 | 0.91× |

The small bootstrap in serial R took 35% longer in the fork. The
difference explains why the same five-worker run gives 3.87× relative
to the fork and 2.85× relative to stock. For tiny maps, stock R was
faster than five workers. Compiler settings can differ between
distributions. The [longer loops in the guide](../2026-12-22-0a1e91c538/README.md)
compare stock and fork builds with matching settings, including the
cost of running serial R with four idle workers. The guide uses a newer
build than these homepage examples.

The [shared lookup study](long-maps/shared-lookup.md) compares
`1564cc5917` with `bd8c3c0f12`. The wakeup and scheduler experiments
below also predate this preview.

## Why isn't speedup linear?

On the longer maps, five workers used 4.87–4.96 cores on average.
For the small bootstrap they used 4.36. With a cache write and an
option change on every draw they used 1.74. In this [CPU profile](worker-cpu.csv)
we subtracted the caller's CPU time from the whole process and divided
by elapsed time. These are medians across 15 warmed calls, measured
without changing the interpreter. An [earlier experiment](long-maps/README.md)
replayed the same assignments on one core and five.

**A busy core runs more slowly.** In a [stock R control](cores.R) each
process timed the entire workload locally, with its inputs already
present. One process ran alone, then five ran concurrently on five
separate physical cores. The order alternated. There was no thread
pool or shared R heap in this experiment. Here are [median times](cores.csv)
over 11 rounds, excluding startup and transfers.

| Work per process | Alone | Per process with five active | Aggregate rate relative to one |
| --- | ---: | ---: | ---: |
| 60 compiled loops | 65.72 ms | 70.96 ms | 4.63× |
| 2,000 small resamples | 39.22 ms | 42.18 ms | 4.65× |
| 60 calls estimating π | 118.49 ms | 130.75 ms | 4.53× |

The last column is five times the first timing divided by the second.
Linux reported about 4.7 GHz after the solo runs and 4.4 GHz after
the concurrent runs. The frequency samples are taken at the end of
each call. This control estimates the size of the hardware effect.
Clock speed alone may not explain it, and 4.5× is no hard ceiling.

**Worker code does a different amount of work.** In a separate
[control](cost.R) a single input contains the entire loop, so one real
worker evaluates `lapply()`. It still pays for one dispatch and return.
The compiled argument loop took [73.51 ms in the session and 66.61 ms
on that worker](cost.csv). Combining that ratio with the 1.08× increase
in per-core time gives a rough expectation of 5 / (0.91 × 1.08), or
5.1× before the remaining scheduling costs.

**Why can five workers show 6.38×?** Looking up a free variable on every
addition took 245.01 ms in the session and 177.17 ms on a single worker.
Both use the same evaluator, but its paths through the runtime differ.
The 6.38× ratio includes that single-worker advantage. Passing the
number as an argument finished sooner at every width, including five
(14.61 ms vs 38.53 ms). An [earlier list loop](long-maps/shared-lookup.md)
shows how the picture changes when the name would otherwise be found
at the end of the search path.

**Every map has some work outside the loop.** The session wakes the
workers, prepares their private state and collects the results in
input order. One map of 200 increments took 0.14 ms in the session
and 0.25 ms on five workers in the control. The homepage times 40
consecutive maps so the pool stays warm.

### Where the time goes

I timed the stages of one map in a separate build of `c6c8fefdf3` with
the same configuration. These [measurements](phases.csv) use monotonic
timestamps around the map and each worker's input loop. Additional
timers cover requests sent to the session and waits while a writer
changes a shared table. We measured two and five workers in three
sessions per width. Here are the five-worker medians in milliseconds
over 15 runs after warmup.

| Map | Start | Loop | Spread | Finish | Total |
| --- | ---: | ---: | ---: | ---: | ---: |
| π | 0.099 | 31.222 | 0.396 | 0.079 | 31.835 |
| 200 × 272 | 0.116 | 1.132 | 0.013 | 0.073 | 1.338 |
| Same draws with cache and progress writes | 0.097 | 13.838 | 0.066 | 0.016 | 14.035 |
| 2,000 × 272 | 0.134 | 10.995 | 0.027 | 0.310 | 11.476 |
| 200 × 17,408 | 0.095 | 31.659 | 0.098 | 0.087 | 31.958 |
| Add an argument | 0.097 | 14.263 | 0.073 | 0.067 | 14.494 |
| Look up a free variable | 0.099 | 38.355 | 0.116 | 0.046 | 38.644 |
| Long calls first | 0.096 | 15.045 | 0.011 | 0.103 | 15.255 |
| One map of 200 increments | 0.099 | 0.031 | 0.006 | 0.076 | 0.213 |

* **Start** measures time from entering the map in C to the first
  worker entering its input loop.
* **Loop** is the average elapsed time spent in that loop per runner.
  It includes evaluation, allocation, index claims and any stalls
  during the loop.
* **Spread** is the interval from the first loop entry to the last
  loop exit minus the average loop duration. This accounts for workers
  starting and finishing at different times.
* **Finish** measures time after the last loop exits, through private
  heap cleanup, handoff and assembly of the ordered answer. Earlier
  runners can start cleanup while other workers are still in the loop.

These parts sum to the total for each observation. Medians need not
add up. The interactive page instead shows the parts from the run
with the middle total time. Start and finish together cost a median
of 0.192 ms, or 14.3% of the small bootstrap. The fraction falls to
0.6% for 17,408 values. With 200 trivial increments it rises to 79%.
The uneven workload lost about 0.011 ms to the spread in loop times.

**What happens inside the loop?** On the larger bootstrap each worker
spent 31.654 ms on CPU out of 31.659 ms. There were no session
requests, pauses for writers or collections. The last worker took
0.014 ms to finish cleanup after the last loop exit. The remaining
handoff and publication took 0.073 ms. In the π simulation, workers
collected their private heaps ten times in total, costing 0.011 ms
per worker. Even with zero queued requests the workers still spend
time on lookups, the shared index and checks for pending writes or
cancellation.

**What changes when workers write?** We added two operations per
draw to the 200 × 272 example, saving each mean in a shared environment
and setting a progress option. The 400 requests took 9.759 ms per
worker on average, including waiting for replies. Waiting to read
tables while a writer updated them took another 1.603 ms. Those
intervals include CPU time. The loop itself spent 4.802 ms on CPU
and 9.036 ms off CPU per worker. No collection ran during the map.

Without the timers, this workload took 13.39 ms on five workers and
7.40 ms serially. The caller used 11.61 ms of CPU to support the map.
If the results only need to be visible at the end, return each score
and update the environment in the caller after `mtlapply()` returns.

### When can the cache wait?

In a [separate comparison](publish.R), both versions return the same
200 means and update the same 200 cache entries. The first makes each
value visible as it arrives and sets a progress option on each draw.
The second updates the cache after the map succeeds. Its option reports
the last input, so it cannot track progress during the map.

```r
means <- mtlapply(input, sample_mean)
keys <- paste0("draw-", input)
list2env(setNames(means, keys), envir = cache)
options(boot.last = keys[length(keys)])
```

| When the cache changes | Width 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: |
| On every draw | 7.18 | 13.71 | 12.47 | 12.16 | 13.92 |
| After the map | 5.25 | 2.95 | 2.09 | 1.66 | 1.44 |

The [times](publish.csv) are medians in milliseconds over 15 warmed
pairs per width, including the final update. The session handled 400
worker requests per parallel map with live writes and zero when it
filled the cache itself. At width one both run in the caller. Updating
once also saves work in serial R. Each pair alternated the order of
the two approaches. Before each trial we reset every cache entry to
`NA_real_` and cleared the option. Afterward we checked every returned
mean and every cache entry against the serial result.

Run `Rscript --vanilla publish.R` with the fork. An optional file path
saves the observations as CSV. The script forces the cache argument
before starting the map so the workers only need the session for writes.
To repeat the original measurements, use the script and R from
`c6c8fefdf3`.

### Starting and finishing small maps

**How much does the pause between maps matter?** The homepage calls
`gc()` before timing, which gives workers time to sleep. In a separate
[experiment](continuous.R) on the packaged fork, the
[median time](continuous.csv) for one small bootstrap with five workers
was 1.33 ms. Twenty separate calls in a row averaged 1.22 ms per map.
The corresponding speedups were 3.83× and 4.15× using the matching
serial controls. The amount of work in each map stayed the same.

### What do the workers have to coordinate?

```text
Session   Prepare the map   Wait for the runners          Assemble in order
                        \                              /
Worker 1                 Claim → evaluate → claim → … → return
Worker 2                 Claim → evaluate → claim → … → return
                           ↑                    ↑
                         One shared index for the map
```

1. The session creates one job per runner, queues the jobs under the
   pool mutex and wakes the workers. In the earlier handoff experiment
   below, dispatch to the first worker running took a median of 76 µs.
2. Each worker takes one index with a relaxed atomic increment. Cores
   have to take turns updating this counter. The worker keeps its own
   results and their indices. Ordinary lookups check pause and cancellation
   flags and read the current binding directly while the session runs R.
   No other thread has to act for a read to succeed.
3. Workers report completion under the pool mutex. For a successful map
   with no warnings, only the last one needs to wake the waiting session.
   The session takes ownership of the results and assembles the output
   in input order. A call already running cannot be divided among workers.

A shared write or the first force of a shared promise may need the
session to act during the map. Session GC can pause workers. These
paths are separate from taking the next input. A worker can collect
its own private heap independently.

**Where does the start and finish time go?** The following handoff,
wakeup, index and scheduling experiments used earlier builds. An
instrumented build split those intervals at the pool signals and the caller's
return from its wait. Here are [median microseconds](handoff.csv)
for a small bootstrap on five workers, after a GC, over 303 calls in
three sessions. Each interval has its own median.

| Interval | µs |
| --- | ---: |
| Prepare the map and queue the jobs | 6.3 |
| Signal the workers | 8.3 |
| End of signaling to first worker running | 56.9 |
| First worker running to first input loop | 26.1 |
| Last loop exit to last worker finishing cleanup | 6.7 |
| Last worker finishing to signaling the session | 0.2 |
| Signal to the session resuming with the pool mutex | 44.5 |
| Service completions and publish the results | 8.7 |
| Read the results, put them in order and release the jobs | 4.7 |

The two waits together took a median of 100 µs. They include scheduling,
mutex acquisition and pool bookkeeping.

The same test also ran a map immediately after the first, a third after
a 10 ms pause and a fourth just after the third. All three took about
1.08 ms, compared with 1.14 ms after a GC. A pause by itself did not
explain the difference. The bootstrap with 2,000 resamples of the
same size spent more time in cleanup (165 µs) and publication (63 µs).
It returned ten times as many results.

**Why can a wakeup take so long?** We [measured blocked threads
directly](wakeups/README.md). On a separate physical core, a direct
wake took about 3 µs back-to-back and 32 µs after a 1.7 ms gap. A short
blocking wait after a map reduced the cost of repeated calls without
spinning.

**How expensive is the shared index?** In a diagnostic build we recorded
the sequence of inputs each runner claimed in one dynamic map. Four
replays followed the identical sequences, twice with the shared increment
and twice without. We alternated the order of the pairs and checked every
answer against `lapply()`. The shipping scheduler always assigns work
dynamically.

The [paired observations](cursor.csv) cover three sessions at five
workers. For each block we subtracted the average time per worker in the
loop without the increment from the time with it. The last column gives
the middle half of the differences. Negative observations can arise from
timing variation.

| Workload | Blocks | Median difference | Middle 50% |
| --- | ---: | ---: | ---: |
| 200 resamples of 272 values | 453 | 0.5 µs | −4.4 to 5.7 µs |
| 2,000 resamples of 272 values | 303 | 4.2 µs | −19.2 to 26.1 µs |
| 200 resamples of 17,408 values | 75 | 19.5 µs | −94.0 to 108.9 µs |
| Estimate π | 75 | −17.1 µs | −547.8 to 272.3 µs |
| Long calls first | 123 | −0.5 µs | −70.2 to 72.8 µs |
| 200 increments | 453 | 0.7 µs | −1.4 to 3.6 µs |
| 20,000 increments | 303 | 73.9 µs | 57.5 to 89.8 µs |

The small bootstrap's median difference was 0.06% of loop time, well
inside the timing variation. For 20,000 increments the difference was
3.6%, positive in 301 of 303 blocks. This measures the cost of updating
the counter with the work assignment held fixed. A different scheduler
could also change the balance of work between cores.

**Would keeping the next input ready help?** We compared the counter
with [three alternative schedules](dispatch.md), including a slot that
an idle worker can take from a busy one. The five-worker bootstrap took
1.079 ms with the counter and 1.082 ms with the session filling slots.
Keeping workers awake briefly helped bursts of small maps at a cost in
CPU time.

## What changed

All workers take one input at a time from the same cursor. The uneven
case puts the 60 long calls first and 1,140 short calls last. It scales
about as well as the balanced loop. A worker can take any unclaimed input.
An input already running stays with its worker.

On `c6c8fefdf3` the caller evaluated arguments supplied in `...` once
before dispatch, even when the function never used them. The current
fork evaluates each argument on first use. In the [control](cost.csv)
the argument and uneven maps both made zero session requests. The
loop with a free variable made 3,145,865 shared
operations, of which zero needed the session. Each lookup still follows
the lexical chain at evaluation time.

The [bootstrap driver](../../bootstrap-scaling.R) varies the number of
resamples and the cost of each one independently. These are separate
measurements from `scaling*.csv`, including a single-worker control.
Even runs reverse the order of widths.

| Resamples × values | `lapply()` | One real worker | Five workers | Speedup |
| --- | ---: | ---: | ---: | ---: |
| 200 × 272 | 5.12 ms | 5.39 ms | 1.38 ms | 3.71× |
| 2,000 × 272 | 50.13 ms | 49.38 ms | 11.48 ms | 4.37× |
| 200 × 1,088 | 11.18 ms | 11.93 ms | 2.79 ms | 4.00× |
| 200 × 4,352 | 35.58 ms | 38.61 ms | 8.61 ms | 4.13× |
| 200 × 17,408 | 145.64 ms | 145.41 ms | 31.85 ms | 4.57× |

At five workers all 15 small bootstrap runs on `c6c8fefdf3` recorded
11,805 shared operations, zero requests to the session and zero time
paused for a session GC. The total can vary with scheduling. Each
worker that claims an input adds one setup operation. A worker that
missed warmup may also look up the name of the S3 methods table
when it first calls `mean()`.

Increasing the number of resamples spreads startup and
return across more work. Increasing the size of each resample gives
the workers more time in the sampling loop for the same number of calls
to R functions. The repeated data are for timing only.

## Instruction counts

For the small bootstrap on `c6c8fefdf3`, we measured one warmed
`mtlapply()` with Callgrind on the minimal threaded build. The
[per-thread counts](instruction-current.csv) include submission,
evaluation and collection. Each row below uses the run with the middle
process total out of three. At width one the session evaluates the map.
For the one-worker control we put the whole `lapply()` in one map item.

| Execution | Session | Workers combined | Total | Extra vs width one |
| --- | ---: | ---: | ---: | ---: |
| Width one | 41,368,308 | 0 | 41,368,308 | — |
| One actual worker | 187,549 | 44,175,340 | 44,362,889 | 7.24% |
| 2 workers | 291,809 | 43,908,736 | 44,200,545 | 6.85% |
| 3 workers | 297,644 | 43,944,513 | 44,242,157 | 6.95% |
| 4 workers | 302,701 | 44,023,025 | 44,325,726 | 7.15% |
| 5 workers | 306,752 | 44,034,756 | 44,341,508 | 7.19% |

The five-worker map executed 2,973,200 extra instructions. Most of
the gap was already present with one actual worker. On five workers,
Callgrind attributed 776,045 instructions to `R_live_lookup`, 244,200
to `R_live_search_binding` and 159,645 to `record_root`. Workers still
find bindings and keep borrowed values alive even when they send no
requests to the session. `SETCAR` added 271,880 instructions and
`GetNewPage` added 241,556. Some paths were shorter, including
`bcEval_loop` (163,924 fewer instructions).

The [function totals](instruction-functions.csv) sum exclusive
instruction counts across the process, grouping by function name
across source files and recursive calls. Functions with a difference
of fewer than 10,000 instructions in either direction at five workers
are grouped in the last row. Inlining can change where instructions
are attributed. The counts measure work, not time spent asleep.

### Earlier instruction profiles

The original 17% estimate came from counting instructions across the
**entire process** during a map. It included the session, the workers,
dispatch, collection and the return to R. One thread runs the map in
the caller. To measure one actual worker, we passed the whole
`lapply()` as a single item to a map with two workers available.

For 200 resamples of 272 values, [three runs](instructions.csv) gave
these median counts in millions. Each percentage compares with the
session in the same revision. The two builds use the same compiler
and configuration as the stock comparison.

| Execution | Before (`bfc25110c7`) | Extra | After (`bd8c3c0f12`) | Extra |
| --- | ---: | ---: | ---: | ---: |
| Session | 34.22 | — | 33.52 | — |
| One worker | 39.53 | 15.49% | 33.75 | 0.69% |
| 2 workers | 39.78 | 16.24% | 33.62 | 0.29% |
| 3 workers | 40.09 | 17.14% | 33.74 | 0.65% |
| 4 workers | 40.33 | 17.84% | 33.83 | 0.92% |
| 5 workers | 40.61 | 18.67% | 33.94 | 1.25% |

At width two the gap shrank from 5.56 million instructions to 99,000.
The parallel call saved 6.16 million instructions. The session saved
another 704,000 on its own run. Both revisions handled 11,802 operations
on session data directly and sent zero requests to the session.

### How much ran on the workers?

We repeated the profile with `--separate-threads=yes`. For each width,
the table uses the run with the middle process total. The
[per-thread counts](instruction-threads.csv) sum to Callgrind's process
count in every run. The percentages compare the sum across the workers
with the full serial call on the same revision. The caller column shows
the rest of the work in the parallel call after the changes.

| Workers | Workers before | vs serial | Workers after | vs serial | Caller after |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 39,392,204 | +15.10% | 33,616,670 | +0.29% | 133,968 |
| 2 | 39,619,625 | +15.77% | 33,456,897 | -0.19% | 161,115 |
| 3 | 39,921,810 | +16.65% | 33,568,897 | +0.15% | 165,603 |
| 4 | 40,161,150 | +17.35% | 33,658,163 | +0.41% | 168,987 |
| 5 | 40,429,513 | +18.13% | 33,753,932 | +0.70% | 184,793 |

At two workers the session went from 161,430 to 161,115 instructions.
Almost all the savings came from the workers. They now execute 62,942
fewer instructions than the serial call. Some operations still cost
more on workers and others cost less. For instance, the worker path
for `unif_rand()` can use its private state directly. In a loop over
local variables, checking whether a binding has become shared still
costs instructions. A worker can publish its own frame through a
closure, so the evaluator has to check who owns the cell on later uses.

For the map of 200 increments, the workers used 1.11 million instructions
between them, slightly less than the 1.12 million in a serial call. The
caller added 159,357 instructions. On such a small job, dispatch and
collection alone can erase the benefit.

### Where the work went

In the first two-worker profile the worker code entered `R_live_lookup`
11,002 times. Only 200 of those reads were for `minutes`. Calls inside
`set.seed()`, `sample()` and `mean()` also look up functions, operators
and methods. For example, the same map looked up `!` 1,800 times and
`length` 1,600 times.

* In the original build, checking read permission, preparing requests,
  looking up names, registering roots and checking cancellation used
  3.21 million instructions in five functions alone. Ordinary reads now
  search the frame directly while the session runs R. Each lookup
  reads the current binding. The collector tracks the **objects** that can outlive
  their bindings. It can skip permanent objects and record a repeated
  handoff once.
* The two interpreters have different bytecode label addresses. Translating
  the same short function used to involve scanning opcode labels and
  searching through previous translations. Indexing both by identity
  leaves the original R objects intact. Translated code now follows
  its execution frame through nested calls and promise evaluation.
* The bootstrap called `unif_rand()` 102,212 times. Reading the active
  random stream directly saved 1.33 million instructions in that function
  alone. Each input still calls `set.seed(i)`. The next input can reuse
  the storage, and still needs its own seed.
* Growing the empty mark stack no longer copies its previous contents.
  When a worker returns an intact, wholly unused page, it can unlink the
  page in one operation. The 192 calls to `ReleasePage` fell from 359,000
  instructions to 10,400.

These are exclusive instruction counts. The five functions in the first
item are `R_live_lookup`, `R_live_request`, `R_live_try_read`,
`record_root` and `R_live_cancelled`. Some work moves between functions
when the compiler inlines a call. The session has costs of its own, so
the individual counts do not sum to the gap.

The [probe](region.R) also measures short loops and a reduced simulation.
In a single run at width two, the overhead for 6,000 nested calls fell
from 17.5% to 0.5%. For 200 increments it fell from 21.6% to 11.8%.
The latter map does little besides starting the work and returning it.
The CPU can also be idle during a wakeup. Use the separate elapsed
measurements above to estimate a speedup.

### How much elapsed time did this save?

We also timed the same two minimal builds without Valgrind. Here are
[elapsed milliseconds](instruction-times.csv) for the bootstrap and
a smaller π simulation of 60 calls drawing 4,096 points each. Each
cell is the median of five session medians, with 12 warmed calls per
session. The [driver](paired.R) checks each result against `lapply()`
and reverses the order of the four modes in even rounds. We alternated
which revision ran first. CPU affinity and compiler options matched.

| Work | Build | `lapply()` | One worker | 2 workers | 5 workers |
| --- | --- | ---: | ---: | ---: | ---: |
| 200 resamples | Before | 4.035 | 5.093 | 2.683 | 1.286 |
| 200 resamples | After | 3.993 | 4.490 | 2.317 | 1.149 |
| 2,000 resamples | Before | 40.861 | 46.178 | 24.681 | 11.970 |
| 2,000 resamples | After | 40.361 | 40.497 | 21.328 | 9.736 |
| 60 small simulations | Before | 13.064 | 11.893 | 6.261 | 2.778 |
| 60 small simulations | After | 13.044 | 11.198 | 5.893 | 2.617 |

The two-worker bootstrap took 13.6% less time at both sizes. With five
workers, 200 resamples took 10.7% less time and 2,000 took 18.7% less.
At 2,000 resamples a single worker went from 13% slower than the
session to within 1%. At 200 resamples the difference is still about
half a millisecond. Counting instructions alone misses the cost of
waking a worker and waiting for it to finish.

### Rebuilding the intermediate commits

We rebuilt each revision and measured the same map at widths one and
two. The [raw counts](instruction-stages.csv) are from **one additional
run per revision**. The executable code in the first and last shared
libraries matched the builds used for the three-run comparison above.
The allocator can move different amounts of memory as pages fill up.
Worker timing also changes the assignment of inputs. Read these as
cumulative measurements. Small differences between neighbors can vary.

| Through commit | Change since previous row | Two workers | Extra vs session |
| --- | --- | ---: | ---: |
| `bfc25110c7` | Original build | 39.64 M | 15.82% |
| `6798b755a8` | Search ordinary frames directly, skip roots for permanent primitives | 38.13 M | 11.37% |
| `85748a6618` | Index opcode labels and object translations | 37.65 M | 10.00% |
| `cc81a4ffe9` | Grow the empty mark stack without copying it | 37.25 M | 8.81% |
| `d210114c5e` | Simplify cancellation checks and request dispatch | 36.76 M | 7.37% |
| `1f6db3ff39` | Read the active RNG stream directly and reuse its storage | 35.36 M | 4.55% |
| `47debca88d` | Unlink intact pages in one operation | 35.00 M | 3.47% |
| `4d6648fc20` | Resolve ordinary reads before constructing a request | 34.76 M | 2.81% |
| `934a3aaf0b` | Inline admitted closures and private promises | 34.31 M | 2.12% |
| `e7806f3b6e` | Read ordinary scalar operands directly | 34.21 M | 2.05% |
| `f8760ee8a1` | Keep interpreter state together and inline translation probes | 33.77 M | 0.75% |
| `bd8c3c0f12` | Simplify the binding search | 33.62 M | 0.29% |

## Futures and the foreground session

The π simulation submits 60 futures and waits for them in input order.
Each future has its own job state, result and completion notification.
A map shares that setup across calls on each runner. The session also
executes R code to submit and collect the futures. The [control](cost.csv)
recorded zero session requests for both in all 15 runs. On `1564cc5917`
the same control needed a median of 210 session requests for the futures.
In a separate [CPU profile](worker-cpu.csv) the caller used 1.94 ms of
CPU for the futures and 0.08 ms for the map. The workers used an average
of 3.60 cores for the futures and 4.90 for the map.

In the current build, workers read ordinary bindings directly while the
session executes R. `wait()` lets the caller sleep until a result is ready.
Repeatedly testing `resolved()` uses CPU but does not send ordinary
worker lookups to the session.

### Bootstrap coordination before and after

Run [coordination.R](coordination.R) with the fork's `Rscript --vanilla`
in a fresh session. It computes the same 12 scores four ways and checks
that they agree. Draw 7 triggers a warning. The paths are keys in an
environment. The script never opens a file. The table compares the
original `63aab4ed51` build with `c6c8fefdf3`. Both used the Ubuntu
24.04 x86-64 package configuration on the same six physical cores.
Each value is the median of 15 warmed runs with four workers on
December 22, 2026. The [600 observations](coordination.csv) cover
one through five threads. The newer build ran first at even widths.

To time other worker counts, pass the width and a CSV path. For example,
`Rscript --vanilla coordination.R 5 five.csv` saves all 60 observations.
The `ms` column includes the explicit `gc()` in both cache cases.
At width one the caller does all the work.

| 12 draws | Earlier session requests | Later session requests | Earlier ms | Later ms |
| --- | ---: | ---: | ---: | ---: |
| Classed cache, progress option and warning | 1,113 | 24 | 20.88 | 16.44 |
| Plain environment, progress option and warning | 454 | 24 | 16.60 | 15.49 |
| Scores with `mean()` | 150 | 0 | 0.89 | 0.32 |
| Scores with `mean.default()` | 0 | 0 | 0.24 | 0.32 |

Here `requests` counts shared operations and `session_requests` counts
the subset that queued for the session. For example, the classed cache
still had 3,066 shared operations at four workers. Only its 12 cache
assignments and 12 option changes required a reply. Every run with two
through five workers sent exactly those 24 requests for either cache
and zero for scoring alone. Counts on the earlier build varied with
scheduling. S3 dispatch, environment metadata and string interning now
run on workers.

The explicit `gc()` explains much of the time in the first two rows.
On the earlier build a worker first forced the reference statistic
during the map. The median pause for that collection was 14.99 ms
with the classed cache. On `c6c8fefdf3` the caller evaluated the cache
and reference statistic before dispatch. There were no joint collections
in those runs, but the caller still paid for `gc()`. The whole classed
example took 14.03 ms at width one. For just 12 scores, even the
read-only version with `mean()` was close to its serial time of 0.37 ms.

To repeat the original comparison, use `coordination.R` from
`c6c8fefdf3` with both builds. That script passed the cache and
reference statistic through `...`. The download computes both in
the caller before the map so requests to evaluate lazy arguments
do not enter the count.

The last comparison reads one unchanged variable 2,000 times in a
future. In the original build, an immediate `wait()` sent zero of 2,002
operations to the session, while a caller looping over `resolved()` and
`thread_poll()` sent all 2,002. In the current build both runs sent zero.
Neither run assigned to the variable.

### Which change removed the requests?

In an earlier experiment we rebuilt each intermediate interpreter and
reran the same script with four workers. The counts on the original
build can vary with scheduling. The [request counts](coordination-stages.csv) cover 15
runs per variant per build. The table shows medians for the classed
cache, a plain environment and the read-only score. Calling
`mean.default()` directly for the score needed zero session requests
throughout.

| Through commit | Change | Classed | Plain | `mean()` |
| --- | --- | ---: | ---: | ---: |
| `63aab4ed51` | Original bootstrap | 1,105 | 449 | 156 |
| `6e08c8d093` | Evaluate supplied arguments before dispatch | 1,090 | 448 | 150 |
| `162763c25e` | Read environment metadata during S3 dispatch | 176 | 183 | 0 |
| `9448642ace` | Read options on workers | 125 | 115 | 0 |
| `14bf18636c` | Expand paths on workers | 95 | 94 | 0 |
| `7a5630af36` | Coordinate shared table changes at the writer | 36 | 36 | 0 |
| `36d92c5a72` | Through local boxing of scalar bindings | 36 | 36 | 0 |
| `2fe10ad153` | Intern strings on workers | 24 | 24 | 0 |
| `3a21228d94` | Read groups of bindings on workers | 24 | 24 | 0 |

The first change moved the explicit collection outside the map.
Reading metadata on the worker made the largest difference for the
classed cache. Polling the read-only future stopped sending lookups
to the session at `7a5630af36`. The six intervening builds up to
`36d92c5a72` all recorded 36 requests for either cache. The final
rebuild matched the executable section of the then-current `libR.so` at
`e94a278795` byte for byte. Small differences between adjacent builds
may be noise.

## Reproduce

Run from the source root. Set `candidate` and `stock` to the two
Rscript executables. For the CPU control `pristine` is the Rscript
from the minimal stock build. Adjust CPU numbers for the host topology.

```sh
export TZ=UTC OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
script=doc/native-threads-site/compare.R
for i in 1 2 3
do
    taskset -c 0-5 "$candidate" --vanilla "$script" "run$i.csv"
    taskset -c 0-5 "$candidate" --vanilla tests/native-thread/bootstrap-scaling.R "$i" "scaling$i.csv"
    taskset -c 0-5 "$stock" --vanilla "$script" --stock "stock$i.csv"
done
e=tests/native-thread/evidence/examples
taskset -c 0-5 "$candidate" --vanilla "$e/cost.R" cost.csv
taskset -c 0-5 "$candidate" --vanilla "$e/publish.R" publish.csv
taskset -c 0-5 "$candidate" --vanilla "$e/continuous.R"
taskset -c 0-5 "$pristine" --vanilla "$e/cores.R" cores.csv
```

For the before and after timings, set `old` and `new` to the
respective minimal builds' Rscript executables. The output gives
the workload, number of calls, mode, median and minimum milliseconds.
In `instruction-times.csv`, mode 0 denotes `lapply()`, −1 is a map
of one input containing the whole loop, and 2 and 5 are map widths.

```sh
for i in 1 2 3 4 5
do
    if [ $((i % 2)) = 1 ]; then set -- "$new" "$old"
    else set -- "$old" "$new"
    fi
    for exe in "$@"
    do
        taskset -c 0-5 "$exe" --vanilla "$e/paired.R" "$i"
    done
done
```

For the instruction counts, set `R` to the path to the minimal build's
`bin/R`. Run the same probe on both revisions from a temporary directory
with Valgrind and its development headers. The `before` column is
`bfc25110c7` and the `after` column is `bd8c3c0f12`. The timing markers
bracket one warmed call and the script checks the complete result against
`lapply()` before and after the measurement.

```sh
cp "$e"/region.* .
"$R" CMD SHLIB region.c
for i in 1 2 3
do
    for w in 1 worker 2 3 4 5
    do
        profile="boot-$w-$i.cg"
        "$R" -d "valgrind --tool=callgrind --fair-sched=yes --instr-atstart=no --callgrind-out-file=$profile" \
            --vanilla --slave -f region.R --args boot "$w"
        callgrind_annotate --auto=no "$profile"
    done
done
```

For the current profile run the command on `c6c8fefdf3` with
`--separate-threads=yes`. Read the `totals:` line in each file
ending in `.cg-01`, `.cg-02` and so on. Thread 1 is the session. In
the one-worker control the other pool member remained idle. Verify
the sum against Callgrind's process total. For the function breakdown
use `callgrind_annotate --auto=no --threshold=100` on each thread of
the run with the middle process total.

Use `long` for 2,000 resamples. The other cases in `region.R` use
widths one and two. Each of these controls ran once per configuration.
Small changes in allocator behavior and worker timing affect the exact
counts.
