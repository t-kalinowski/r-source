# Pool wakeups and publication

With two workers, the median paired wall time for 4,096 shared writes
fell by 5–8% in both full series. The paired medians also fell for
continuous runs of two-input identity maps. They rose for the first
map in a fresh process.

The [request flag change](../README.md#session-request-flags) used release
stores for jobs waiting for a reply. `2e337d189e` extends the same rule to
worker availability, session progress and the publication queue. Each
poller rechecks the flag under the pool mutex. The session takes that
lock to drain the queues. The reader admission protocol is unchanged.

On this x86-64 build, the number of memory exchanges in `threads.o` fell
from 52 to 31. These counts include inlined copies of the stores.
The control's `libR.so` matched the executable code of `6fe9b4230a` byte
for byte. The trial's code matched `2e337d189e` after consolidating the
stores into one helper.

## One call and continuous runs

The cells give median paired wall time ratios of **release / control**
for **one warm call / drop / keep**. Below one means less time. Drop
retains the final answer. Keep retains every answer.

| Workload | Workers | 8 rounds | 12 rounds |
|---|---:|---:|---:|
| Two identities | 2 | 0.998 / 0.939 / 0.947 | 0.827 / 0.943 / 0.957 |
| Two identities | 5 | 0.921 / 0.935 / 0.948 | 1.026 / 0.901 / 0.948 |
| 200 increments | 2 | 1.090 / 0.969 / 0.975 | 0.909 / 0.925 / 0.972 |
| 200 increments | 5 | 0.975 / 0.972 / 1.085 | 1.033 / 1.006 / 1.006 |
| Submit and wait | 2 | 1.021 / 0.976 / 0.969 | 0.975 / 0.987 / 1.009 |
| Submit and wait | 5 | 0.609 / 0.995 / 1.006 | 0.970 / 1.000 / 0.999 |
| Scalar writes | 2 | 0.926 / 0.939 / 0.943 | 0.924 / 0.919 / 0.935 |
| Scalar writes | 5 | 0.931 / 0.952 / 0.940 | 0.950 / 0.992 / 0.947 |
| List writes | 2 | 0.932 / 0.933 / 0.938 | 0.943 / 0.946 / 0.951 |
| List writes | 5 | 0.887 / 0.963 / 0.944 | 0.952 / 0.924 / 0.964 |

In the repeat, two-worker scalar writes used less CPU time in 11 of
12 drop pairs and all 12 keep pairs. The median CPU ratios were 0.924
and 0.939. At five workers, only six scalar drop pairs took less wall
time. The middle half of those ratios ranged from 0.945 to 1.302.

Results for futures and five-worker increments varied. For example,
the 0.609 ratio for one future had quartiles of 0.405 and 1.309.
The five-worker increment loop retaining all answers took 8.5% longer
in the initial series and 0.6% longer in the repeat.

Each continuous run timed 50,000 identity maps, 2,000 increment maps,
10,000 futures or 12 write maps. Every write map sent 4,096 requests
to the session. The benchmark recorded 7–18 automatic collections for
identity and 9–11 for increments. The future and write loops recorded
none.

## First use

We repeated the two-input case in two more series. Each fresh process
ran one first map, then a warmup followed by 100 ms of idle time and
one timed map. The first map includes pool creation. Times are medians
in microseconds. The ratio column gives the median of within-round
ratios, which can differ from the ratio of the two time columns.

| Rounds | Workers | Phase | Control | Release | Ratio (quartiles) | Release faster |
|---:|---:|---|---:|---:|---:|---:|
| 40 | 2 | First | 391 | 416 | 1.050 (0.905–1.214) | 15/40 |
| 40 | 5 | First | 492 | 498 | 1.058 (0.861–1.159) | 17/40 |
| 40 | 2 | After idle | 129 | 125 | 0.935 (0.792–1.169) | 23/40 |
| 40 | 5 | After idle | 130 | 131 | 0.932 (0.750–1.442) | 23/40 |
| 96 | 2 | First | 360 | 377 | 1.058 (0.922–1.161) | 34/96 |
| 96 | 5 | First | 435 | 460 | 1.046 (0.986–1.204) | 27/96 |
| 96 | 2 | After idle | 131 | 123 | 0.977 (0.817–1.117) | 56/96 |
| 96 | 5 | After idle | 124 | 129 | 1.014 (0.908–1.226) | 45/96 |

In both series, the median first-call ratio exceeded one in either
build order at both widths. The code layout also changed.
`R_live_init_evaluator()` started 16 bytes later in the release library.
The paired measurements alone cannot attribute the startup difference
to the stores. After idle, the interquartile ranges all included one.
Median CPU use during the idle interval was zero at millisecond
resolution for each build and width.

## Reproduction

Use the [same build settings](../README.md#reproduction) with GCC 13.3
on Linux x86-64. Use `6fe9b4230a` as control and `2e337d189e` as release.
The libraries used the same launcher, standard packages and BLAS.
Run the [benchmark](../../../../map-benchmark.R) in a fresh process for
each build and width. Use the first command in the initial series and
repeat. Use the second for both startup series.

```sh
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
taskset -c 0-5 "$Rscript" --vanilla tests/native-thread/map-benchmark.R \
  "$width" full identity increment future write_scalar write_list
taskset -c 0-5 "$Rscript" --vanilla tests/native-thread/map-benchmark.R \
  "$width" quick identity
```

Start with control and release at width two, then the same order at
width five. Reverse the full order on even rounds. Swap the starting
build after every pair of rounds. The four series cover 624 processes
and 27,328 samples.

- [Full runs](rounds.csv) and [startup runs](startup.csv) give process
  medians in execution order. Wall time is per call. CPU milliseconds
  cover the whole sample, including all threads. `quiet_ms` measures
  CPU use over the idle interval. The shorter startup loops made 1,562
  calls with no automatic collections.
- [Paired results](paired.csv) include quartiles and medians of the
  ratios, counts of lower and equal times, and the median paired wall
  ratio by build order. Each build's median and unscaled median absolute
  deviation use the process medians. Ratios are blank if a control time
  was zero.
- [Host measurements](host.csv) estimate CPU use by other processes
  from Linux CPU counters. Other work averaged 0.535, 1.386, 1.183 and
  0.278 of the six selected CPUs across the four series. Pressure is
  the fraction of wall time with runnable tasks waiting for a CPU.
