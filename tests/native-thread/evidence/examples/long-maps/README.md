# Where the time goes with five workers

On the longer examples, the five workers used **4.86 to 4.95 cores** on
average. Most of the gap from 5× came from each worker needing more CPU
time for its share. The session was usually asleep.

In [longer runs](sustained.md) with over 400 ms of serial work,
five workers kept 4.95 to 4.99 cores busy. Those runs also measured
one actual worker, to separate scaling from the difference between
evaluating R code in the session and on a worker.

The [shared lookup comparison](shared-lookup.md) repeats the list
loop with a newer build. It varies which interpreter first looks up
`list` and measures one through five workers.

Changing when workers [collect temporary objects](heaps.md) improved
the π simulation and the bootstrap with 2,000 resamples in a separate
build. The measurements below use the original collection thresholds.

## The gap from 5×

These are [fresh measurements](budget.csv) on the packaged Linux x86-64
fork at `bd8c3c0f12`. The machine is the six-core i7-8700K used for the
[homepage examples](../README.md). Times are in milliseconds.

| Work | Serial | Ideal | Extra worker CPU | Idle | Five workers | Speedup |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Bootstrap 2,000 × 272 | 39.80 | 7.96 | 1.25 | 0.27 | 9.48 | 4.20× |
| Bootstrap 200 × 17,408 | 138.91 | 27.78 | 0.51 | 0.27 | 28.56 | 4.86× |
| Estimate π | 141.74 | 28.35 | 2.17 | 0.59 | 31.10 | 4.56× |
| Add an argument | 54.68 | 10.94 | 1.07 | 0.35 | 12.35 | 4.43× |
| Long calls first | 57.19 | 11.44 | 1.22 | 0.30 | 12.95 | 4.42× |
| Look up a free variable | 219.74 | 43.95 | −12.91 | 0.44 | 31.47 | 6.98× |
| For comparison, π via 60 futures | 141.74 | 28.35 | 1.84 | 15.48 | 45.67 | 3.10× |

* **Ideal** is elapsed time for `lapply()` in the same build divided by five.
* **Extra worker CPU** is the average CPU time per worker minus the ideal.
  This includes the cost of a different evaluator, setup and cleanup,
  lower clock speeds and time on CPU stalled on memory. The worker's faster
  free-variable lookup can more than offset the other costs.
* **Idle** is elapsed time minus average worker CPU time. It includes
  launch and return, workers sleeping or descheduled, and early finishers
  waiting out the slowest input. It measures available worker capacity
  left unused. The caller may be working at the same time.

The last three components add to elapsed time before rounding. For
2,000 resamples the workers used 46.07 ms of CPU in total. Even if they
could use all five cores from entry to return, that much CPU work would
take 9.21 ms, or **4.32×**. The session used another 0.18 ms of CPU.
Adding it to wall time would count some intervals twice.

Sixty futures give a different result. They used about as much worker
CPU as the π map, but only 3.30 cores on average. The session submitted
and collected individual jobs and serviced a median of 207 requests from
the workers. The π map had zero. The idle column includes all gaps between
jobs and does not attribute them all to these requests.

## Where do workers wait?

A [separate trace](phases.csv) timed the input loop on each worker using
both a monotonic clock and its own CPU clock. The following intervals
partition a map in the diagnostic build. Each entry is a median over 33
maps in three sessions, so the columns need not sum to the median total.

| Work | Start | Loop CPU | Off CPU in loop | Uneven starts and finishes | Cleanup | Return | Total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 2,000 × 272 | 0.133 | 8.972 | 0.001 | 0.019 | 0.188 | 0.138 | 9.506 |
| 200 × 17,408 | 0.111 | 28.207 | 0.001 | 0.096 | 0.014 | 0.075 | 28.519 |
| π | 0.099 | 30.259 | 0.001 | 0.504 | 0.005 | 0.062 | 30.924 |
| Argument | 0.102 | 11.516 | 0.154 | 0.079 | 0.001 | 0.057 | 11.920 |
| Long calls first | 0.100 | 12.105 | 0.163 | 0.005 | 0.005 | 0.096 | 12.466 |

Start ends at the first loop entry. The two loop columns average across
the five workers. The next column is the time between first entry and
last exit less the average loop duration. Cleanup measures the time from
the last loop exit until the last worker finishes its job. Return includes
publication and placing results in order. The trace stops before logging.
Setup and cleanup can consume CPU, so these stages cut across the CPU and
idle columns of the first table.

* The bootstrap and π maps sent no requests to the session. Neither
  session GC nor a native call paused the workers. For 2,000 resamples,
  even the difference in finishing times cost less than one typical
  resample. [Replaying the same assignments without the shared index](../README.md#what-do-the-workers-have-to-coordinate)
  saved about 0.004 ms in the earlier experiment.
* The argument examples passed `weight` through `...`. Typically each
  worker waited once for the first evaluation of that shared promise.
  On the regular loop a worker spent 0.139 ms parked. Subsequent additions
  used the value directly. Ordinary reads in the free-variable example
  made zero trips to the session.
* In 32 of 33 π maps each runner evaluated 12 inputs. A slower final
  input can still add time, even with an even split. Work already running
  on another core cannot be reassigned.

## What changes when four other cores get busy?

We recorded each worker's input indices in a dynamic map. A diagnostic
build then replayed those same five lists, once on a single worker in
sequence and once on five workers concurrently. Each list kept its own
evaluation and private heap in both cases. Both replays still updated
the shared index. We checked every sequence and every result. The order
of the replays alternated.

These [loop CPU times](replays.csv) are averages per runner, summarized
over 33 paired rounds. The last column gives the median paired change.

| Work | Alone | Together | Change |
| --- | ---: | ---: | ---: |
| 2,000 × 272 | 8.246 | 8.994 | +8.8% |
| 200 × 17,408 | 25.866 | 28.093 | +8.8% |
| π | 26.147 | 30.268 | +15.3% |
| Argument | 10.694 | 11.503 | +7.6% |
| Long calls first | 11.256 | 12.117 | +7.8% |
| Free variable | 30.577 | 32.866 | +7.3% |

Linux reported about 4.70 GHz with one core busy and 4.40 GHz with five.
At the same cycles per input that alone would add 6.8% to the time, taking
a 5× speedup to 4.68×. The frequencies are samples taken after each call.
They do not measure the exact number of cycles or establish a ceiling.

We repeated the comparison with [independent R processes](independent.csv).
Each had its own session, worker and input on its own physical core.
The target process always did the same job. In the second column of
timings the other four processes ran a compiled addition loop. In the
third they did the same computation as the target. A process-shared
barrier synchronized the starts. The median fraction of the target
interval when all five were active exceeded 99.8% for each workload.

| Worker CPU per call | Alone | Four adders | Four matching jobs |
| --- | ---: | ---: | ---: |
| 12 compiled loops | 11.18 | 11.94 | 11.94 |
| 400 resamples of 272 | 8.31 | 8.88 | 9.09 |
| 40 resamples of 17,408 | 25.86 | 27.78 | 27.93 |
| 12 π calls of 50,000 points | 26.08 | 27.93 | 29.26 |
| Just the random draws | 23.75 | 25.46 | 25.48 |

The first slowdown survives removing all shared R state. The second
depends on the workload. With the same five active cores, doing the
vector arithmetic in all five processes costs more than doing the random
draws alone. These controls used 30 paired rounds across three sessions
and rotated the target core.

## Where does the CPU time go?

We attached a CPU timer to each thread in the unmodified package using
the fork's opt-in native interface. A Linux signal handler recorded the
instruction address during each map. We matched the addresses to symbols
from the unstripped build after verifying the executable sections of
`libR.so` and `stats.so` against the installed libraries. The
[function counts](hotspots.csv) and [grouped shares](cpu.csv) cover two
separate profiling runs. Samples describe where CPU time is spent,
including time stalled on memory. They cannot identify a cache miss.

* **2,000 × 272** had 21,324 worker samples. Drawing and seeding,
  including the sampling loop and math library, used 45.5%. The two
  bytecode evaluator functions used 9.0%, binding reads 6.9% and
  obtaining pages 2.9%. Each input runs `set.seed()`, `sample()` and
  `mean()`, and returns a separate object.
* **200 × 17,408** had 21,813 samples. The corresponding sampling and
  math share rose to 87.2%. Indexing and the mean took about 9.3%.
  The same few function calls now do far more work per result.
* **π** had 22,073 samples. Random generation took 82.7%, vector
  arithmetic 12.0%, and the comparison and reduction 4.1%. On a single
  worker the arithmetic took 3.4%.
* **Argument** had 22,095 samples. The bytecode loop and `DATAPTR`
  accounted for 99.3% of them.

## How to read the comparisons

The first table uses 39 warmed calls per case across three fresh
sessions. The order alternated and an explicit GC preceded each timed
call. We measured the process and calling thread with CPU clocks,
subtracted the latter, and divided by five. Elapsed time and mean worker
CPU time each use their median. Every result was compared with
`lapply()` outside the timer. The common CPU mask was 0–5, with one
hardware thread per physical core. BLAS and OpenMP were single-threaded.

The trace and replay builds add instrumentation, which can change the
speed of compiled code. Compare values within each experiment. For
example the diagnostic compiled loop took 11.92 ms versus 12.35 ms in
the package. The independent processes run one worker with an inner
`lapply()`, which also differs from a dynamic map. The comparisons
establish the scale of each effect. They cannot assign every fraction
of a millisecond to a unique cause.
