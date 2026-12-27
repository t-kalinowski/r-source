# Waiting for futures and shared writes

With two workers, the result for short futures reversed. In both
continuous loops, polling took longer in all six original rounds and
less time in all six rounds of the [repeat](#repeat-under-lower-load).
With five workers, both runs showed lower median wall and CPU times for
shared writes when the pool coalesced notifications.

Unrelated CPU-intensive builds put a heavy, variable load on this host
during the first run. Neither run controlled competing work, so these
measurements cannot isolate the effect of host load. The two worker
counts use different reference revisions, so they cannot measure scaling.

## Continuous calls under heavy load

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

## Repeat under lower load

Six more [rounds](repeat/rounds.csv) used the same builds, order and CPUs.
During the [128-second repeat](repeat/load.csv), other work averaged
3.25 of 12 logical CPUs, including 1.22 on CPUs 0–5. System-wide CPU
pressure (`some`) covered 7.2% of elapsed time. The table uses the same
[paired wall time ratios](repeat/paired.csv) for **drop / keep**.

| Workers | Change | One future | Batch of 128 | Scalar writes | List writes |
|---:|---|---:|---:|---:|---:|
| 2 | Poll for short futures | 0.462 / 0.521 | 0.781 / 0.811 | 1.014 / 1.013 | 0.994 / 1.019 |
| 2 | Poll for session replies | 1.082 / 1.098 | 0.965 / 1.041 | 0.775 / 0.804 | 0.795 / 0.786 |
| 5 | Coalesce notifications | 0.897 / 0.922 | 0.881 / 0.966 | 0.368 / 0.380 | 0.360 / 0.418 |
| 5 | Poll for binding updates | 1.007 / 1.016 | 0.977 / 1.005 | 0.915 / 0.943 | 0.876 / 0.862 |

Polling for short futures lowered [median drop time](repeat/summary.csv)
from 23.8 to 10.7 µs per call. The paired CPU ratios were 0.784 for drop
and 0.879 for keep. The warm and burst wall ratios also reversed to
0.537 and 0.465. On startup and after idle, polling was faster in three
of six rounds each. Polling for session replies shortened both write
workloads in every round, but the drop and keep CPU ratios ranged from
1.080 to 1.135.

With five workers, coalescing notifications cut wall and CPU time for
both write workloads in every round. Batch results varied. For keep,
the median paired wall ratio was 0.966 (quartiles 0.816–1.058), while
the separate build medians rose from 1.15 to 1.22 ms per batch. Polling
for binding updates also changed direction for scalar writes in keep,
from 1.175 in the first run to 0.943 (0.780–1.036) in the repeat.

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
