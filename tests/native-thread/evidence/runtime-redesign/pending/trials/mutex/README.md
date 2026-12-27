# Contention on the worker pool mutex

The gains depend on available CPUs. On six CPUs, glibc's adaptive
mutex reduced elapsed time by 14–16% for continuous two-input
identity maps and 23–40% for maps that repeatedly wrote to shared
environments. On one CPU with two workers the identity loops took
14–16% longer.

On six CPUs, the drop loop for 200 increments took 3% longer with
two workers in the median pair. With five it took 6% less time.

## Six paired rounds on six CPUs

Each cell gives the median ratio **adaptive / ordinary** for the drop
and keep loops. Drop retained the last answer and keep retained all
answers. CPU time includes all threads. Moving the ordinary mutex
from `.bss` to `.data` gave a second control.
The [layout check](layout.csv) found identical `.text` and `.rodata`
in this control and the adaptive build. They differed by one byte in
`.data`, inside the mutex.

| Operation | Workers | Wall | CPU | Wall vs moved | CPU vs moved |
|---|---:|---:|---:|---:|---:|
| Two identities | 2 | 0.855 / 0.841 | 0.928 / 0.919 | 0.857 / 0.861 | 0.928 / 0.935 |
| 200 increments | 2 | 1.030 / 1.008 | 1.033 / 1.006 | 0.999 / 1.030 | 1.001 / 1.024 |
| One future | 2 | 0.981 / 0.962 | 0.983 / 0.962 | 0.937 / 0.969 | 0.934 / 0.973 |
| Scalar writes | 2 | 0.689 / 0.710 | 0.694 / 0.713 | 0.715 / 0.724 | 0.718 / 0.722 |
| List writes | 2 | 0.746 / 0.768 | 0.745 / 0.770 | 0.755 / 0.781 | 0.755 / 0.785 |
| Two identities | 5 | 0.846 / 0.862 | 0.927 / 0.925 | 0.864 / 0.853 | 0.935 / 0.919 |
| 200 increments | 5 | 0.938 / 0.964 | 0.943 / 0.968 | 0.903 / 0.898 | 0.916 / 0.923 |
| One future | 5 | 0.937 / 0.962 | 0.940 / 0.965 | 0.974 / 0.942 | 0.970 / 0.946 |
| Scalar writes | 5 | 0.677 / 0.652 | 0.688 / 0.669 | 0.684 / 0.653 | 0.703 / 0.667 |
| List writes | 5 | 0.603 / 0.598 | 0.608 / 0.606 | 0.615 / 0.607 | 0.620 / 0.611 |

Single warm identity calls varied. At two and five workers the ratios
against the original control were 0.890 and 1.052. Calls after 100 ms
idle gave 1.023 and 1.011. Bursts of 40 calls gave 0.822 and 0.792
and finished sooner in all six pairs at each width.

Voluntary context switches per process fell 90–93% against both
controls. With five workers the median counts were 91,360 for the
original, 86,434 for the moved control and 6,722 for the adaptive
mutex. Involuntary switches were infrequent and varied in direction.

## Two workers on one CPU

Against the original control, both identity loops took longer in
all six pairs. Elapsed and CPU ratios were 1.157 and 1.136 for
drop and keep respectively. A single warm call gave 1.078, a burst
gave 1.151 and a call after idle gave 1.004. Continuous scalar and
list writes took 3–5% more elapsed and CPU time. The continuous
increment and future loops changed by less than 1.4%. Voluntary
switches rose 4.6% and involuntary switches fell 3.2%.

## Lock acquisition

A separate probe timed reacquiring the pool lock after a worker
poll that saw work (W) and at the end of a runner (H).
The [95th percentile](locks.csv) for W on identity maps fell from
4.86–5.19 µs to 0.84–0.86 µs across the widths and loops.
The median rose from 71–98 ns to 145–224 ns. These intervals
include scheduling and probe overhead. They can overlap across
workers. The table uses runs without probes.

The original and adaptive builds each passed 23 public checks and a
library identity check in regular, AddressSanitizer and ThreadSanitizer
builds. The checks covered map results, RNG streams, scheduler events,
nested waits, collection and conditions.

## Reproduction

Start with `068785bb5a` on Linux x86-64. We used a Core i7-8700K,
glibc 2.39, GCC 13.3 with `-g -O2`, a shared R library and reference
BLAS. In `src/main/threads.c` change only the initializer for
`pool_mutex` from `PTHREAD_MUTEX_INITIALIZER` to
`PTHREAD_ADAPTIVE_MUTEX_INITIALIZER_NP`. For the second control
keep the original initializer and insert
`__attribute__((section(".data")))` immediately after the variable
name. For the diagnostic runs the measurement archive includes
`mutex/trace.patch` and `mutex/adaptive_trace.patch`. Apply each
separately to the original source.

Run the [benchmark](../../../../../map-benchmark.R) in a fresh process
for each build and width, two workers then five, on CPUs 0–5.

```sh
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
taskset -c 0-5 "$build/bin/Rscript" --vanilla "$benchmark" "$width" full \
    identity increment future write_scalar write_list
LOCK_EVENTS="$new_csv" taskset -c 0-5 "$traced/bin/Rscript" --vanilla \
    "$benchmark" "$width" quick identity increment
```

Start with original, moved and adaptive in each ordinary run.
Reverse the entire launch order on even rounds and rotate the first
build after each pair of rounds. Repeat with two workers on CPU 3
using the original and adaptive builds. For the probes alternate
forward and reverse order with the original first in round one.
The 95th percentile uses the sorted interval at zero-based index
floor((count − 1) × 0.95). Take the median across processes.

Run `python3 -B summary.py` with Python 3.10 or newer to recompute
the ratios from [per-process medians](rounds.csv). The measurements
archive contains the raw observations and independent checks in
`mutex/`.
