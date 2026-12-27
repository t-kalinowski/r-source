# Where the time went in two short maps

In six paired rounds, the intermediate revision `edd2341600` took
**10.17 µs per two-input map** at width two in the drop loop, down from
**19.08 µs** on the baseline `e898f6b99e`. The median time after the last
worker handed off its answer fell from 7.79 to 1.32 µs. The two calls
to `identity` overlapped in 25.8% of candidate maps and 48.5% of baseline
maps in that loop.

The [trace](README.md#reading-the-intervals) measures wall time inside
the map and excludes the R wrapper. The continuous **drop** loop retains
the last answer. In that phase each process ran 1,562 maps for `identity`
and 62 maps for 200 increments.

| Inputs | Width | Baseline µs (MAD) | Candidate µs (MAD) | Baseline / candidate (quartiles) |
|---|---:|---:|---:|---:|
| Two identities | 2 | 19.08 (0.18) | 10.17 (0.19) | 1.87 (1.87–1.91) |
| Two identities | 5 | 19.27 (0.11) | 9.98 (0.18) | 1.92 (1.87–1.96) |
| 200 increments | 2 | 87.12 (0.87) | 78.46 (0.51) | 1.11 (1.10–1.13) |
| 200 increments | 5 | 68.32 (9.10) | 47.47 (0.65) | 1.38 (1.26–1.49) |

The [paired timings](pairs.csv) also cover first use, a call after
100 ms idle, a warm call, bursts of 40 and continuous **keep** loops.
At width two the candidate took 102.10 µs after idle, 53.14 µs warm
and 10.17 µs in bursts for two identities. At width five the middle
half of the after-idle ratios included one for both workloads.

## Did the two calls overlap?

Each cell under the three activity cases gives **map count / median
map time in µs** for drop. The last column measures only the time common
to the two `R_forceAndCall()` intervals on maps where they intersected.

| Width | Build | One active | Two disjoint | Two overlapping | Common µs |
|---:|---|---:|---:|---:|---:|
| 2 | Baseline | 3,817 / 19.94 | 1,012 / 18.97 | 4,543 / 19.03 | 0.141 |
| 2 | Candidate | 3,414 / 8.14 | 3,537 / 10.95 | 2,421 / 10.72 | 0.411 |
| 5 | Baseline | 3,985 / 20.53 | 1,028 / 19.04 | 4,359 / 19.10 | 0.124 |
| 5 | Candidate | 3,572 / 8.07 | 3,518 / 10.92 | 2,282 / 10.75 | 0.344 |

The baseline admitted two runners even when one claimed both inputs.
The candidate admitted only one in that case. Its lowest median times
were for those maps. At width two, dispatch alone took 2.35 µs with
one active runner, 4.02 µs with two disjoint calls and 3.16 µs with
overlap. The schedule determines which case occurs, so these differences
do not estimate the effect of forcing a particular schedule.

In the [serial study](serial/), ordinary `lapply()` took 2.802 µs per map
on the candidate in drop, including the wrapper and benchmark loop. The
shorter call to `identity` took 0.436 µs when traced. Perfect overlap
could save that much if both evaluations retained their serial cost and
the rest of the path stayed unchanged. In the [stack trace](../switches/),
entry and return alone took 1.115 µs per runner. Worker overlap includes
argument forcing and preemption. It does not measure savings over serial R.

The [counts and timings](identity.csv) and
[intervals by case](identity-intervals.csv) include rare cases. At width
five only one of six candidate maps after idle had overlapping calls.
Its 5.268 µs of overlap is one observation. The [activity counts](activity.csv)
also cover increments.
For 200 inputs, `common` requires all active runners' **first** calls
to overlap. `no_common` still allows overlap between some runners or
during later iterations.

## Starting workers and reserving random streams

The first map in each process had two inputs. Times are medians in µs.

| Width | Build | Total | Pool | Evaluator | Workers | Launch | Eager | Deferred | RNG |
|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 2 | Baseline | 430.8 | 246.3 | 95.2 | 125.2 | 95.1 | 25.1 | — | 33.5 |
| 2 | Candidate | 310.8 | 164.4 | 68.2 | 83.3 | 75.5 | — | 24.5 | 2.0 |
| 5 | Baseline | 532.7 | 347.6 | 95.2 | 241.0 | 193.9 | 40.3 | — | 37.0 |
| 5 | Candidate | 405.6 | 226.0 | 68.4 | 143.4 | 135.2 | — | 31.3 | 2.0 |

[Pool setup](README.md#starting-the-worker-pool) includes evaluator
initialization and worker creation. The worker creation time includes
`pthread_create()` (Launch) and, on the baseline, eager stack allocation
for the whole pool. Deferred allocation on the candidate covers just the
last runner and falls outside pool setup. The [initializer study](startup/)
tested primitive lookup separately.

Both revisions reserve six random draws per map with the default policy.
The baseline also initializes the stream jump tables on first reservation.
The candidate defers that work until a task draws a random number
(`afc5b6bb01`). Neither callback draws any. For two identities at width
two, reservation in drop took 0.398 µs on the baseline and 0.210 µs on
the candidate. This trace does not measure first use of a worker's RNG.

## Dispatch, execution and return

The [intervals](intervals.csv) below cover drop in µs. Each worker
interval follows the runner that handed off last. Other workers can
be computing during dispatch. A baseline runner that claimed nothing
can still hand off last.

| Inputs | Width | Build | To queue | Dispatch | Entry | Loop | Finish | Publication |
|---|---:|---|---:|---:|---:|---:|---:|---:|
| Two identities | 2 | Baseline | 3.68 | 4.76 | 1.15 | 1.10 | 0.52 | 7.79 |
| Two identities | 2 | Candidate | 1.06 | 2.59 | 1.18 | 1.42 | 0.88 | 1.32 |
| Two identities | 5 | Baseline | 3.71 | 4.77 | 1.17 | 1.11 | 0.53 | 7.84 |
| Two identities | 5 | Candidate | 1.05 | 2.55 | 1.18 | 1.43 | 0.88 | 1.32 |
| 200 increments | 2 | Baseline | 4.49 | 4.92 | 1.54 | 61.52 | 1.95 | 12.37 |
| 200 increments | 2 | Candidate | 1.48 | 2.69 | 1.28 | 65.29 | 1.04 | 5.41 |
| 200 increments | 5 | Baseline | 5.21 | 8.66 | 1.51 | 26.52 | 2.41 | 14.97 |
| 200 increments | 5 | Candidate | 1.50 | 3.56 | 1.34 | 28.08 | 5.74 | 6.34 |

Publication fell at both widths. The worker's own `handoff` interval,
part of the Finish column, grew. For 200 increments at width five it
rose from 1.15 to 5.48 µs. It includes returning to the worker loop
and reacquiring the pool lock. The baseline spent 4.03 µs placing results in input
order and 1.53 µs scanning results and preserved objects across workers
in that case. These [baseline timings](README.md#measuring-the-old-return-path)
can overlap other work. The build comparison combines multiple changes.

## Reproduction

Use the [quick trace](README.md#running-the-trace) from `edd2341600`
at widths 2 and 5 with a fresh output directory for each build and run.
Supply [the baseline source](README.md#measuring-the-old-return-path)
when measuring `e898f6b99e`. Odd rounds ran
`e898f6b99e` first and `edd2341600` second. Even rounds reversed that
order. Each round ended with the separate stack trace. We used CPUs 0–5
on an Intel Core i7-8700K with GCC 13.3, `-g -O2` and one thread each
for OpenMP and OpenBLAS. Clock reads and recording can change scheduling.

Exclude the untimed warmups. Sum stages within each map before taking
medians. In [trace order](README.md#reading-the-intervals), the six
groups are `prepare` through `submit`, `wake` through `admit`, `stack`
plus `invoke`, `loop`, `cleanup` through `handoff` and `publish` plus
`release`. Independently calculated medians need not add to the total.

Times and rates report the median, unscaled median absolute deviation
(MAD) and quartiles across process values. Each process contributes its
median map time and the fraction of maps with overlap. For ratios, divide
the baseline process median by the candidate's within each round first.
Counts pool the six rounds. Case timings use only rounds containing that
case. One contributing round has no spread estimate.
