# Polling when workers share a CPU

At width two on one logical CPU, turning off the polling window cut
the median time for two inputs in the drop loop from 70.4 to 24.0 µs.
Using glibc's adaptive mutex as well took 28.3 µs. All four paired
rounds favored the ordinary mutex without polling for this workload,
both with results retained and with only the last result kept.

## What varied

In each build at `068785bb5a` we replaced only `threads.o`. Apply
the listed patches independently. The [plan](plan.md) describes the
wakeup checks under the mutex.

| Build | Pool mutex | Poll window |
|---|---|---|
| Control | Ordinary | Existing |
| [Adaptive](../mutex/adaptive.patch) | Adaptive | Existing |
| [Skip](skip.patch) | Ordinary | Skip on one allowed CPU |
| [Both](both.patch) | Adaptive | Skip on one allowed CPU |

On Linux, workers inherit the creator's CPU affinity. Skip and Both
sample it immediately before creating the first worker. They skip
polling only if the query succeeds and exactly one CPU is allowed.
A CPU quota can still limit throughput when several CPUs are allowed.
The hint stays fixed when the pool grows or affinity changes later.
It leaves the number of workers and the protocol for waking them
unchanged.

## One CPU

Each cell gives **warm / drop / keep** wall time per operation.
Warm times a single call after one warm-up. Drop keeps the last
answer in a continuous loop and keep retains them all. The medians
are across four fresh sessions for each build at width two. The
[direct comparisons](one/contrasts.csv) give within-round ratios,
unscaled median absolute deviations, CPU times and context switches.

| Operation | Control | Adaptive | Skip | Both |
|---|---:|---:|---:|---:|
| Two identities, µs | 69.9 / 70.4 / 71.7 | 76.9 / 80.3 / 82.9 | 38.6 / 24.0 / 25.5 | 45.7 / 28.3 / 30.4 |
| 200 increments, µs | 181.7 / 206.2 / 252.1 | 190.4 / 213.2 / 244.9 | 155.4 / 148.4 / 188.4 | 162.6 / 152.2 / 198.9 |
| Future and wait, µs | 57.7 / 50.7 / 51.9 | 44.6 / 50.4 / 52.1 | 24.8 / 17.5 / 19.0 | 28.7 / 25.6 / 27.6 |
| 4,096 scalar writes, ms | 139.6 / 139.7 / 140.9 | 144.4 / 146.0 / 145.4 | 29.9 / 29.9 / 30.8 | 39.3 / 41.3 / 39.9 |
| 4,096 list writes, ms | 141.8 / 141.6 / 142.0 | 147.7 / 148.4 / 148.7 | 31.6 / 31.4 / 31.5 | 41.5 / 42.2 / 42.9 |

Skip beat Control and Both in all 40 continuous comparisons against
each. With the adaptive mutex and no polling, the two continuous
future loops took 45–47% longer than with Skip. The write loops took
29.2–39.5% longer. The first two-input map took 284 µs with Skip and
352 µs with Control. The first call after 100 ms idle took 65 µs
and 91 µs respectively.

Process CPU time tracked wall time in the continuous loops. The
drop loop for futures used 17.4 µs of CPU per call with Skip and
50.8 µs with Control. The median number of voluntary switches per
session was 963,351 with Skip, 992,396 with Control and 1,137,529
with Both. These totals include startup and checks.

## Six CPUs

The mask allows all six CPUs, so all four builds poll. The table
shows median within-round **warm / drop / keep** wall time ratios.
Values below one favor the numerator. Width zero uses serial
`lapply()` and never starts workers. The [full comparisons](six/contrasts.csv)
include the other serial cases.

| Operation | Width | Adaptive / Control | Skip / Control | Both / Control | Both / Adaptive |
|---|---:|---:|---:|---:|---:|
| Balanced | 0 | 0.966 / 1.022 / 1.027 | 0.923 / 0.977 / 1.012 | 0.940 / 0.971 / 1.017 | 0.973 / 0.961 / 0.977 |
| Two identities | 2 | 1.179 / 0.856 / 0.879 | 0.965 / 1.041 / 1.010 | 1.175 / 0.872 / 0.870 | 1.161 / 1.007 / 0.999 |
| 200 increments | 2 | 0.895 / 0.984 / 0.989 | 0.901 / 0.978 / 1.029 | 1.070 / 0.972 / 0.975 | 1.096 / 0.974 / 0.985 |
| Balanced | 2 | 1.040 / 1.002 / 1.037 | 0.966 / 0.984 / 0.975 | 0.986 / 0.942 / 0.962 | 0.955 / 0.934 / 0.971 |
| Future and wait | 2 | 0.798 / 0.995 / 0.958 | 1.242 / 0.987 / 0.949 | 0.953 / 1.049 / 0.954 | 1.029 / 1.087 / 0.987 |
| 4,096 scalar writes | 2 | 0.692 / 0.715 / 0.692 | 0.957 / 0.965 / 0.907 | 0.687 / 0.683 / 0.644 | 0.974 / 0.986 / 0.986 |
| 4,096 list writes | 2 | 0.757 / 0.764 / 0.729 | 0.974 / 0.994 / 0.963 | 0.760 / 0.749 / 0.721 | 0.995 / 0.980 / 0.989 |
| Two identities | 5 | 0.891 / 0.819 / 0.839 | 2.031 / 1.014 / 0.994 | 1.813 / 0.858 / 0.872 | 2.192 / 1.033 / 1.041 |
| 200 increments | 5 | 0.942 / 0.912 / 0.915 | 0.904 / 1.169 / 1.056 | 0.986 / 0.951 / 0.938 | 1.012 / 1.014 / 1.024 |
| Balanced | 5 | 0.959 / 1.038 / 0.986 | 0.926 / 0.974 / 1.000 | 0.916 / 0.999 / 0.950 | 0.985 / 0.962 / 0.964 |
| Future and wait | 5 | 0.853 / 0.978 / 0.979 | 0.985 / 0.991 / 0.972 | 0.908 / 0.964 / 0.971 | 1.117 / 0.996 / 0.991 |
| 4,096 scalar writes | 5 | 0.658 / 0.665 / 0.653 | 1.010 / 1.035 / 1.011 | 0.661 / 0.680 / 0.665 | 1.005 / 1.016 / 0.999 |
| 4,096 list writes | 5 | 0.622 / 0.602 / 0.619 | 1.008 / 1.000 / 1.021 | 0.623 / 0.607 / 0.620 | 1.017 / 1.008 / 1.003 |

Both beat Control in all 48 paired write measurements across the
three phases and two widths. The median session counts of voluntary
switches fell from 58,264 to 5,762 at width two and from 90,036 to
6,600 at width five. The two-input map took 13–14% less time in
the continuous loops, though the single warm call at width five
took 81% longer. At width two the future drop loop took longer
in all four rounds, with a median increase of 4.9%.

Serial balanced arithmetic also varied. Both took a median of
2–4% less time than Adaptive across the three phases. These builds
place the interpreter loop 32 bytes apart. The measurements cannot
isolate the effect of code placement.

## Repeating the measurements

Use the [single-CPU workload](one/public.R) on CPU 3 and the
[six-CPU workload](six/public.R) on CPUs 0–5. Each launch takes the
width, `full` and the cases listed in the [plan](plan.md). Set
`EXPECTED_LIBR` to the absolute path of the loaded library. Limit
OpenBLAS and OpenMP to one thread each. Follow each series'
`processes.csv` in order, using a fresh R process for every row.
Even rounds reverse the previous round. The first library rotates
every two rounds.

We also ran [a gated check](single.R) on each regular, ASan and TSan
build under `taskset -c 3`. All twelve passed. The check includes
a width change, a two-way dependency between map inputs, collection
during an argument request, a nested wait and cancellation.

To verify the launch order, observations, pairings and contrasts,
run from this directory with Python 3.10 or later.

```sh
for trial in one six
do
    python3 -B ../operations/verify.py "$trial"
    python3 -B contrasts.py "$trial"
done
```
