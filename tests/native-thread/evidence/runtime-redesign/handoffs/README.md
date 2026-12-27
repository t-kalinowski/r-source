# Waiting for futures and shared writes

With two workers, polling for short futures took more wall and CPU time
in all six rounds of both continuous loops. With five workers, median
wall and CPU times for batches of 128 futures and for shared writes fell
after the pool began coalescing notifications.

Unrelated CPU-intensive builds put a heavy, variable load on this host.
Results may differ on a quiet machine. The two series start at different
revisions, so comparing widths would also compare different code.

## Continuous calls

The references are `ae79a50dea` for two workers and `c7669ad4dd` for five.
Each row compares a revision with its predecessor in that series. Cells
give median paired wall time ratios for **drop / keep**. Drop retains
only the last result. Keep retains them all. Below one means less time.

| Workers | Revision and change | One future | Batch of 128 | Scalar writes | List writes |
|---:|---|---:|---:|---:|---:|
| 2 | `26af17a1b6` Poll for short futures | 1.844 / 1.875 | 1.348 / 1.247 | 1.015 / 0.950 | 0.942 / 0.996 |
| 2 | `1a6446bafe` Poll for replies from the session | 1.018 / 0.930 | 0.883 / 1.012 | 2.095 / 1.723 | 1.605 / 1.222 |
| 5 | `b2fb698214` Coalesce notifications on the pool descriptor | 0.933 / 0.932 | 0.821 / 0.940 | 0.751 / 0.702 | 0.876 / 0.624 |
| 5 | `d5f8ec837e` Poll before sleeping for a binding update | 1.039 / 0.989 | 1.076 / 0.961 | 0.634 / 1.175 | 0.990 / 0.718 |

Polling for short futures raised median wall time per call in the
10,000-call drop loop from 38.7 to 71.3 µs. The paired CPU ratios were
1.914 for drop and 1.783 for keep. The wall ratios were 0.903 on the
first call, 1.405 after 100 ms idle, 1.586 after warmup and 2.163 in
bursts of 40 calls.

Polling for session replies raised median time per scalar write in drop
from 19.3 to 45.6 µs. At five workers, polling for binding updates gave
mixed results. For scalar writes in drop, the middle half of the paired
ratios spanned 0.392–1.471. In keep, median time per scalar write rose
from 25.5 to 38.1 µs while time per list write fell from 23.2 to 10.6 µs.

## Reading the measurements

Each [round](rounds.csv) used one fresh process per revision. For each
workload and phase, the [summary](summary.csv) gives the median and
unscaled median absolute deviation of six process medians. The columns
`samples` and `calls` count samples per process and calls per sample.
Wall time is in µs per call. CPU milliseconds cover the whole sample
across threads, with idle CPU recorded separately. Per-write times
divide the time for one map by 4,096, including dispatch and final reads.

The [paired comparisons](paired.csv) give medians and quartiles of
within-round ratios (later / earlier) and counts of lower times. Equal
CPU ticks count as ties. CPU comparisons are blank if an earlier time
rounded to zero milliseconds.

## Reproduction

The builds used GCC 13.3 with `-g -O2` on Linux x86-64 (Intel Core
i7-8700K). Each revision's `libR.so` used the same launcher and standard
packages. Run the [benchmark](../../../map-benchmark.R) from `3cee86c5a2`
at `width` 2 then 5, each starting with its reference. Reverse all six
builds on even rounds. Set `Rscript` to the corresponding launcher.

```sh
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
taskset -c 0-5 "$Rscript" --vanilla tests/native-thread/map-benchmark.R \
  "$width" full future batch write_scalar write_list
```

## A separate polling trial

A [separate trial](extra-poll.csv) compared `ed8a337942` with an uncommitted
change that let a worker poll again if it woke for a dispatch and found no
work. Six paired rounds per width used `full identity increment future`.
For bursts of 40 two-input identity maps, the median paired CPU ratio was
1.125 at both widths. At each width, zero of six rounds had lower wall time
for identity in all three phases (`burst`, `drop` and `keep`). The change
was set aside.
