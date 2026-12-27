# Waiting for shared binding readers

A session closing the binding tables can find a reader about to finish a
lookup. `c11bff728a` lets the session poll that reader's slot for about
4 µs before waiting on the condition variable. It rechecks the slot under
the pool mutex. Readers still announce themselves and signal as before.

## Six cores

With five continuous readers, adaptive polling reduced the median paired
time per write in a burst by 14% and process CPU time by 10%. Readers
completed 7% more shared lookups per second. Five-worker list maps took
5–7% less wall and CPU time. The two-worker list changes were smaller.
Scalar wall ratios across both widths ranged from 0.993 to 1.017.

The [paired results](paired.csv) compare polling to immediate waiting
within each round of one build. The list columns below give **warm /
drop / keep**. Burst columns cover the session writing with five readers.

| Poll budget | Other CPUs | List wall, 5 workers | List CPU, 5 workers | Burst wall | Burst CPU | Lookups/s |
|---|---:|---:|---:|---:|---:|---:|
| Adaptive | 0.180 | 0.932 / 0.940 / 0.948 | 0.929 / 0.944 / 0.951 | 0.861 | 0.898 | 1.071 |
| 1 µs | 2.057 | 0.971 / 0.824 / 0.911 | 1.030 / 0.946 / 1.012 | 0.576 | 0.494 | 0.822 |
| 4 µs | 2.299 | 0.874 / 0.887 / 1.037 | 0.921 / 0.886 / 0.979 | 0.503 | 0.570 | 0.657 |
| 1 µs repeat | 0.709 | 0.941 / 0.999 / 0.981 | 1.001 / 0.988 / 0.895 | 1.120 | 1.135 | 2.012 |
| 4 µs repeat | 0.940 | 1.063 / 0.909 / 0.944 | 1.000 / 0.984 / 0.948 | 0.883 | 0.906 | 1.057 |

Other processes occupied about two of the six CPUs during the first
fixed-window runs. The session often finished sooner while readers did fewer
lookups per second. Comparing absolute times between runs confounds the
window with system load.

The repeats used the same libraries under lighter load. With a 4 µs
budget, bursts were faster in all six pairs. Isolated write p99 fell in
all six, with a median paired ratio of 0.820. The five-worker list
results varied by phase. With two workers, list maps ran faster in
five of six pairs in each phase. The 1 µs repeat split evenly on burst
time while readers completed more lookups per second in all six pairs.

## Polls and delays

In [separate counting runs](events.csv), five-worker list maps made
253,952 writes per mode and budget. Adaptive polling observed a release
in 5,941 of 5,943 polls. Condition waits fell from 6,038 to two. The 1 µs
window caught 2,457 releases in 4,086 polls. The 4 µs window caught 3,240
in 4,213 polls and reduced condition waits from 4,476 to 949. Five-worker
scalar maps reached the poll only 246 times in the adaptive run.

With both threads on one CPU all 34 polls missed. For continuous reads
the [longer timing runs](tails.csv) show the cost below the roughly 3 ms
scheduling delays. We examined p99.5 after seeing that p99.9 often fell
among those long delays. Each row represents eight pairs of processes
and 32,000 timed assignments per mode. Counts cover delays of at least
20 µs and less than 1 ms.

| Budget | Paired p99 | Paired p99.5 | Higher p99.5 | Count, control / poll | CPU | Lookups/s |
|---|---:|---:|---:|---:|---:|---:|
| Adaptive | 1.033 | 1.564 | 8/8 | 98 / 189 | 1.007 | 0.996 |
| 1 µs | 0.958 | 1.024 | 4/8 | 347 / 309 | 1.009 | 1.003 |
| 4 µs | 0.973 | 1.059 | 7/8 | 566 / 498 | 0.990 | 1.000 |
| 1 µs repeat | 0.979 | 1.118 | 6/8 | 249 / 221 | 0.999 | 1.008 |
| 4 µs repeat | 0.806 | 1.021 | 4/8 | 235 / 237 | 0.995 | 0.984 |

The 4 µs repeat split evenly at p99.5. The shorter window left more
list writes waiting on the condition variable, and the adaptive window
increased p99.5 in every pair. A fixed 4 µs budget reuses the pool's
existing polling loop without carrying its budget between writes.

## Reproduction

Use the [shared write build settings](../README.md#reproduction) at
`1370f9facd`. The runs used GCC 13.3, `-g -O2` and reference BLAS on
Linux x86-64 with an Intel Core i7-8700K. Apply [switch.patch](switch.patch)
with `git apply` to a disposable source copy. Set `WRITER_POLL=0` when
building the test library. Two fresh processes use the
same library in each pair. `WRITER_POLL` selects the path once at pool
startup. The driver checks the mode printed at exit.

For adaptive polling leave `static int spin;` inside `R_live_close_reads`.
The budget starts at 32 µs, doubles on a hit and halves on a miss,
within 16–128 µs. For the fixed builds replace only that declaration
with `int spin = 1;` or `int spin = 4;`. The same helper checks the time
after groups of 32 loads. The budget is approximate.

Run from the source root with `study` pointing to this directory and
`Rscript` to the selected build. Use fresh output directories per build.

```sh
bash "$study/compare.sh" "$Rscript" full full-results
bash "$study/compare.sh" "$Rscript" tail tail-results
```

- The [driver](compare.sh) reverses the entire order on even rounds.
  Six rounds on CPUs 0–5 run the [writer](writer.R) with continuous reads
  or a sum between reads, then [maps](../../../../map-benchmark.R) with
  two and five workers. Each map has 4,096 session writes. Use the median
  of seven warm samples and one 12-map sample each for drop and keep.
- Discard writer sample zero. Each retained sample times 10,000 writes
  together and 500 separately, summing a vector between isolated writes.
  The single-write interval includes clock overhead. Use the median of
  two samples per process. For eight rounds on CPU 0, use 100,000 and
  2,000 writes instead. Compute p99 and p99.5 from all 4,000 retained
  individual delays per process in the tail runs.
- Wall times are µs per write. CPU covers all threads for each phase.
  Reader rates sum lookup deltas divided by each worker's sampling
  interval. Absolute rates are millions per second. Ratios are medians
  of paired quotients. Quartiles use R's default interpolation. Other
  CPU use is busy time on the selected CPUs from `/proc/stat` less
  process CPU time, divided by elapsed time. Tick resolution can give
  small negative estimates near zero.

For counts only, apply [counts.patch](counts.patch) after the switch
patch and before choosing a budget. Rebuild and run the same commands
with profiles `counts` and `counts_one` in new directories. Each runs
two rounds. Each pair of consecutive `WRITER_COUNTERS` records in a log
brackets one map sample or writer phase. Subtract the first from the second.
Discard writer sample zero and sum across phases. Reader slots count
all announcements seen at close. `locked` counts those still present
under the mutex. A poll can observe a release, miss it but find the slot
clear on recheck (`late`), or reach a condition wait (`blocked`).
`waits` includes retries. The writer's windows include table closures
from surrounding R work. Only the separate counting build records these
events.
