# Why can waking a worker take tens of microseconds?

A signal makes a blocked thread runnable. The scheduler still has to run
it. An idle core may have powered down, and a [condition wait](https://man7.org/linux/man-pages/man3/pthread_cond_wait.3p.html)
must reacquire its mutex before it returns. The [57 µs measured earlier](../README.md#what-do-the-workers-have-to-coordinate)
started **after** signaling five workers and ended when the first was
about to evaluate a job. It included scheduling, locking and removing
a job from the queue.

## One receiver, outside R

One thread computed a sum of squares and then woke another on a separate
physical core. We repeated this on three pairs of cores of the same
i7-8700K running Linux 6.8. The [medians](wakes.csv) below include 1,200
observations per cell. We timed from just before notification to the
receiver returning from its wait.

| Work on sender between handoffs | Condition variable | Semaphore | Private futex |
| --- | ---: | ---: | ---: |
| Back to back | 2.29 µs | 2.28 µs | 2.97 µs |
| About 21 µs | 2.63 µs | 2.62 µs | 2.54 µs |
| About 174 µs | 3.03 µs | 2.94 µs | 3.07 µs |
| About 1.72 ms | 32.29 µs | 32.11 µs | 32.01 µs |

At the longest interval, the sender returned from the [futex wake](https://man7.org/linux/man-pages/man2/FUTEX_WAKE.2const.html)
in 0.72 µs. All 1,200 calls woke a blocked thread. In the back-to-back
case 1,068 calls found a blocked thread. Those took 3.00 µs to resume.
After the long interval, putting the two threads on the two hardware
threads of one physical core reduced that time to 4.73 µs.

In a [separate pass](states.csv) we read the destination CPU's Linux
idle-state counters immediately before signaling and after the reply.
At the shortest interval, 1,482 of 1,500 samples counted a C1 exit.
At the longest interval, 1,490 counted C8 or C10. These counters describe
Linux's view of idle states. They cannot establish precisely how deep
the hardware slept or split the delay into scheduler and hardware time.
The combined evidence points to waking an idle core as a major cost here.

## Five workers in R

To measure reacquiring the pool mutex, we used a temporary build with
a blocking futex per worker. We took timestamps on either side of
the lock. Across 480 maps of 200 resamples, the first runner spent
a median of **0.14 µs** acquiring it and the caller spent **0.20 µs**.
These are measurements of the diagnostic path. The normal condition
variable combines wakeup and locking.

The [map timings](maps.csv) use four sessions per configuration. Each
includes 120 measurements of each of four cases, after GC, immediately
after that map, after a 2 ms pause and immediately after the paused map.
The first and last worker times below start **before** signaling.
Each column reports its own median.

| Five workers on CPUs 0–5 | Send | First runner | Last runner | Caller resumes | Entire map |
| --- | ---: | ---: | ---: | ---: | ---: |
| One condition per worker | 4.58 µs | 37.33 µs | 73.66 µs | 36.50 µs | 1.074 ms |
| One futex per worker | 4.45 µs | 34.00 µs | 69.14 µs | 37.08 µs | 1.083 ms |
| Broadcast a condition | 2.27 µs | 45.40 µs | 73.87 µs | 36.30 µs | 1.074 ms |
| Wake all on a futex | 2.31 µs | 40.90 µs | 70.99 µs | 36.70 µs | 1.072 ms |

In a separate comparison with each thread pinned to a logical CPU,
placing one worker on the caller’s CPU cut the caller’s wait from
35.93 to 5.37 µs. Map time fell from 1.072 to 1.044 ms. Forcing the
two to share CPU time could be costly when the caller has concurrent
work. Temporarily placing only one worker on the caller’s CPU let
that worker start sooner but left the last worker
about 72 µs from dispatch. A pipe wakeup also failed to deliver a
consistent speedup.

## One short blocking wait

[Linux considers the nearest timer](https://docs.kernel.org/admin-guide/pm/cpuidle.html)
when choosing how deeply to sleep. The experiment gives each idle worker
one timed condition wait immediately after a map. The worker can wake
as soon as a job arrives. If the deadline expires with no work queued,
the worker goes back to its ordinary indefinite wait.

```text
Finish a map runner
        │
        ├── Work queued ──────────────► Take the next job
        │
        └── Queue empty ──► Block with an 80 µs deadline
                                      │
                           Check the queue again
                                      │
                            Still empty? Park indefinitely
```

The deadline is a hint. Timer coalescing and scheduling can delay
expiration. No user-space loop checks for work while the worker waits.
We traced four isolated maps and saw each of five workers time out
once after each map, then block without a deadline until work or shutdown.
The cost on an idle system is one extra wakeup per idle runner.

[The timing sweep](waits.csv) compared 30, 80 and 160 µs worker waits,
short caller waits and combinations. Worker-only waits gave similar
results across the three lengths. We chose 80 µs for a separate build
that keeps the caller's existing wait and leaves background jobs alone.
The measurements below are for the worker-only policy in the sweep.
Each row compares 48 paired blocks in three sessions. CPU time includes
a 2 ms observation period after each block to count late wakeups.

| Five workers | CPUs | Usual wait | Short wait | Paired elapsed change | Paired CPU change |
| --- | --- | ---: | ---: | ---: | ---: |
| 40 maps of 200 increments | 0–5 | 3.017 ms | 2.467 ms | −17.9% | −7.9% |
| 40 maps of 200 increments | 0–11 | 3.116 ms | 2.794 ms | −9.8% | −4.2% |
| 20 bootstraps | 0–5 | 20.752 ms | 19.970 ms | −3.4% | −1.6% |
| 20 bootstraps | 0–11 | 19.795 ms | 19.169 ms | −3.1% | −1.3% |

The 0–5 mask allows one logical CPU per physical core. The 0–11 mask
allows both. An isolated bootstrap changed little. Five consecutive
maps of 20,000 increments took 0.7% longer on CPUs 0–5 with the short
worker wait. CPU time does not measure energy consumption. Other
processors, idle governors and background loads may give different results.
No system power settings were changed.

## Check with a standalone patch

We rebuilt the fork with only the 80 µs worker wait and compared it
with the same build after reversing that change. The worker always
blocks when idle. A map can still take the next input immediately.
These experiments left the branch's runtime unchanged.

The [independent comparison](verification.csv) used four pairs of fresh
sessions on CPUs 0–5, alternating launch order. Every result from the
23,808 measured maps matched `lapply()`. Each percentage is the median
of 48 changes between corresponding rounds. Negative values mean less
elapsed time or CPU time.

| Workers | 40 maps of 200 increments | CPU change | 20 bootstrap maps | CPU change |
| ---: | ---: | ---: | ---: | ---: |
| 2 | −6.1% | +1.9% | −2.2% | −1.5% |
| 3 | −8.3% | +1.6% | −2.6% | −1.6% |
| 4 | −10.9% | −0.8% | −3.5% | −2.3% |
| 5 | −16.5% | −4.9% | −3.7% | −1.7% |

At five workers the 40 small maps took 2.99 ms with the usual wait
and 2.52 ms with the patch. The 20 bootstrap maps took 20.42 and
19.65 ms. The 20,000-increment case again got slightly slower, by
1.2%. A single large bootstrap changed by less than 1%.
