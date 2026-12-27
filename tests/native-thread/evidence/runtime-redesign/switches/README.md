# Timing worker stack switches

The [consecutive jobs comparison](consecutive/) measures how often a worker
can start another job on its current stack and what changes for real waits.

At the intermediate revision `edd2341600`, entering an evaluation stack
and returning from it took a median **1.115 µs per map runner**. A parent
that had to give up the worker and resume later spent **1.091 µs** on
that extra pair of transfers. The child also entered and exited its own
stack. The [dispatch comparison](../dispatch/results.md) with
`e898f6b99e` used separate runs. We traced switches only on `edd2341600`
for that comparison.

| Transfers | Observations | Median, ns | MAD, ns | Middle half, ns |
| --- | ---: | ---: | ---: | ---: |
| Map runner enters | 43,885 | 534.5 | 1.0 | 534–535.75 |
| Map runner exits | 43,885 | 577.5 | 2.5 | 576.25–580.25 |
| Entry and exit of the same runner | 43,885 | 1,115 | 1.0 | 1,114–1,116 |
| Parent parks | 24,576 | 554 | 5.5 | 549.75–559 |
| Parent resumes | 24,576 | 535 | 2.0 | 533.25–536.75 |
| Park and resume for the same wait | 24,576 | 1,090.5 | 6.0 | 1,086–1,099.5 |

The [summary](summary.csv) gives medians, unscaled median absolute
deviations and quartiles of [six process medians](rounds.csv). We added
the two durations of each pair before taking medians. All 24,576 maps
completed without a suspension. Each of the 24,576 child waits suspended
the parent once. Consecutive clock reads took a median 17 ns in both
workloads. No clock cost was subtracted.

## Running the trace

Use Python 3.10 or newer and a completed Linux `--enable-R-shlib` build
from this checkout. Choose a new output directory. Use `--source` for
a different checkout matching the build. To reproduce the historical
table, use the script and build at `edd2341600`. We ran that version once
after each [pair of dispatch traces](../dispatch/results.md#reproduction)
on the same six physical cores, using fresh output paths each time.

```sh
taskset -c 0-5 python3 -B tests/native-thread/evidence/runtime-redesign/switches/measure.py \
  /path/to/build /tmp/switch-run > /tmp/switch-summary.csv
```

The script uses the [dispatch trace](../dispatch/) build rules to add
timestamps to a temporary copy of `live.c` and link a disposable `libR.so`.
It checks the results of two workloads in separate R processes.

- `map.csv` covers 4,096 two-input `mtlapply(1:2, identity)` calls at
  width two. Each call admits one or two runners. No runner suspends.
  A worker can start another runner on the same stack before returning
  to its native stack.
- `wait.csv` covers a parent waiting on 4,096 successive
  `background(identity, i)` calls at width one. Each child needs the
  parent's worker, so every wait parks the parent and resumes it once.
  The child has its own entry and exit.

Raw rows are in execution order within each worker. The `maps` and
`futures` columns count jobs started on that worker before the transfer.
A resumption starts no new job. The exit reporter runs after shutdown
has joined every worker, so the last return is included even if the
caller received its answer while the worker was still polling.

In `counts.csv`, `physical_pairs` counts entries and matching exits.
`avoided_pairs` is the number of jobs minus entries in that run. Two
schedules can admit different numbers of runners. Compare avoided pairs
with the jobs in the same run.

The summary reports quartiles in nanoseconds. `enter+exit` sums the
transfers around one or more map runners on a worker. `park+resume`
sums the two transfers for one parent wait. Both exclude the interval
between the transfers. Worker times can overlap. A single observation
has no reported quartiles.

Each interval runs from just before `swapcontext()` to arrival on the
destination stack, including first entry on a new stack. Stack allocation,
context creation, interpreter setup, scheduling and R evaluation are
outside these intervals. Wall time includes any preemption. `clock`
measures two consecutive reads of the same monotonic clock before each
switch. The timings include clock overhead.
