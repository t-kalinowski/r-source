# When to stop polling

We kept the existing adaptive window. Skipping polls helped when the
caller and both workers shared one logical CPU. With six cores available,
gains on individual calls often disappeared on sustained runs. Polling
again after a worker missed its chance to take an input also gave mixed
results.

## Skipping polls after repeated misses

In `39fa304d6d` a poll starts with a 32 µs budget. A hit doubles the
next budget up to 128 µs. A miss halves it down to 16 µs. In the
[trial](backoff.patch), a miss at 16 µs sends the next six waits
straight to the existing condition check. Polling then restarts at
32 µs. Sustained misses budget 48 µs of polling per eight waits.

Each cell gives **one warm call / continuous drop / continuous keep**.
Values are median paired wall-time ratios, trial divided by control.
Smaller values favor the trial.

| Workload | One CPU, 2 workers | Six cores, 2 workers | Six cores, 5 workers |
|---|---|---|---|
| Two identities | 0.679 / 0.742 / 0.752 | 0.914 / 1.012 / 1.022 | 0.944 / 1.030 / 0.971 |
| 200 increments | 0.860 / 0.917 / 0.946 | 1.062 / 0.996 / 0.978 | 1.045 / 0.943 / 0.955 |
| Submit and wait | 0.492 / 0.785 / 0.807 | 0.882 / 1.020 / 1.016 | 0.775 / 0.997 / 1.015 |
| 128 futures | 0.931 / 0.880 / 0.880 | 1.018 / 1.021 / 1.017 | 1.013 / 0.994 / 1.045 |
| 4,096 scalar writes | 0.969 / 0.944 / 0.940 | 1.043 / 0.987 / 1.003 | 1.011 / 1.004 / 1.013 |
| 4,096 list writes | 0.968 / 0.987 / 0.971 | 1.000 / 0.963 / 0.991 | 1.033 / 1.007 / 1.014 |

On one CPU the median drop time for two calls to `identity` fell from
71.3 to 52.9 µs per map. Submitting a future and waiting fell from
53.7 to 42.4 µs. CPU time tracked elapsed time in both cases. The
first future was slower in five of six pairs.

On six cores the two-worker drop and keep times for `identity` rose
in five of six pairs. With five workers, all six pairs improved the
sustained increment times and all six slowed the warm call. The
median CPU use over 100 ms idle was zero at the timer's millisecond
resolution for both policies in both full runs.

## Polling after a wakeup

In an [earlier trial](extra-poll.patch) against `ed8a337942`, a worker
woken for an input another worker had already claimed polled again
before sleeping. No pair improved the burst, drop and keep times
together on the two-input map at either width. Median paired burst
CPU time rose 12.5% at both widths. Other activity on the host was
high, limiting conclusions about the size of the effect.

## Reproducing the comparisons

The [table](polling.csv) uses the [public map workloads](../../../map-benchmark.md)
on Linux x86-64, an Intel Core i7-8700K and GCC 13.3 with `-g -O2`.
Build each reference and a copy with its linked patch applied via
`git apply`. Only `threads.c` changed within each pair. We linked
against the same remaining objects in each comparison.

For `backoff-one`, run each command for the control, then the trial,
in fresh processes from the source root. Reverse the full order on
even rounds. Use six rounds in each series.

```sh
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
bench=tests/native-thread/map-benchmark.R
taskset -c 3 "$Rscript" --vanilla "$bench" 2 full identity increment
taskset -c 3 "$Rscript" --vanilla "$bench" 2 full future batch write_scalar write_list
```

- `backoff-free` used CPUs 0–5 at widths two and five. Other activity
  on the selected CPUs averaged 0.193 CPU during this run and 0.002 CPU
  on CPU 3 during `backoff-one`.
- `backoff-busy` used CPU 11 and the quick profile under heavy load.
  For 200 increments the middle half of the drop ratios spanned 0.81–2.97.
- `extra-poll` used CPUs 0–5 with `full identity increment future`
  in one process per build and width, at widths two and five.

Each process contributes its median per phase. The CSV reports medians
and unscaled median absolute deviations across processes. Times in µs
are per call. CPU times in ms cover the whole sample of `calls` calls.
`ratio`, `q1` and `q3` give the median and inclusive quartiles of
within-round wall-time ratios. `faster` counts pairs where the trial
took less wall time. `cpu_ratio` uses the same method for CPU time.
It is blank when any control sample had zero measured CPU time.
Idle CPU columns apply only to the first call after an idle interval.
