# CPU time after a burst

The [map benchmark](../../../../map-benchmark.R) uses `proc.time()` to
measure CPU time during 100 ms of inactivity after one call. On this
build R [truncates user and system time](../../../../../../src/unix/sys-unix.c)
to whole milliseconds. The [polling window](../../../../../../src/main/threads.c)
between jobs ranges from 16 to 128 µs per worker. A median of zero
with the original timer can therefore hide the CPU cost of polling.

## Results

After a burst of 40 two-input maps at width two, the process CPU clock
advanced by a median of 322 µs in the first 50 ms and 16 µs in the next
50 ms. A session running `lapply()` recorded 13 and 15 µs. The difference
between intervals can include work that workers did before the last
call returned. For 200 increments at width two, the median difference
was 806 µs, more than three times the two workers' combined 256 µs
nominal polling window.

To include late charges, we measured process CPU time from the start of
the burst through both quiet intervals. Across all six rounds, the
candidate used less CPU on this measure than the previous build at both
widths for all three workloads. Compared with the baseline, it used
more CPU for the two map workloads and less for futures in every round.

The table gives medians in microseconds for `edd2341600`, with 54 samples
per row. Width zero uses the same build's serial `lapply()`. Burst times
cover 40 calls. Total CPU includes the burst and both 50 ms intervals.
Restart measures one call after those intervals. We computed each
median separately, so the component medians need not add up to the total.

| Workload | Width | Burst wall | Burst CPU | First 50 ms CPU | Next 50 ms CPU | Total CPU | Restart wall |
|---|---:|---:|---:|---:|---:|---:|---:|
| Two identities | 0 | 188.6 | 188.8 | 13.3 | 14.6 | 219.9 | 38.1 |
| Two identities | 2 | 650.6 | 1,472.3 | 321.8 | 15.7 | 1,857.7 | 118.9 |
| Two identities | 5 | 738.6 | 1,859.3 | 285.3 | 15.2 | 2,178.9 | 119.8 |
| 200 increments | 0 | 4,566.2 | 4,566.3 | 14.1 | 14.8 | 4,605.2 | 140.3 |
| 200 increments | 2 | 5,198.7 | 9,598.5 | 821.0 | 15.5 | 10,811.1 | 238.6 |
| 200 increments | 5 | 3,329.9 | 14,102.4 | 1,271.3 | 16.9 | 15,447.7 | 233.9 |
| Submit and wait | 0 | 99.7 | 102.6 | 13.4 | 14.0 | 137.7 | 29.1 |
| Submit and wait | 2 | 320.3 | 324.3 | 389.5 | 14.9 | 740.8 | 93.7 |
| Submit and wait | 5 | 321.6 | 333.1 | 396.0 | 16.0 | 749.6 | 94.2 |

The extra CPU column subtracts the second quiet interval from the first
in each candidate sample. It shows the median alongside the 10th and
90th percentiles. Across the six threaded cases, the session thread's
median difference stayed within 1 µs of zero.

The last two columns compare **total CPU** with the baseline
(`e898f6b99e`) and previous build (`a10bc7ef5e`). We used `idle/raw.csv`
in the measurement archive. For each round, we summed `burst_process_ns`,
`quiet_process_ns` and `control_process_ns` within each sample and divided
the candidate median of nine sums by the reference median. The table
reports the median of the six ratios. A ratio below one means the
candidate used less CPU.

| Workload | Width | Extra CPU, µs | 10th–90th, µs | Total vs baseline | Total vs previous |
|---|---:|---:|---:|---:|---:|
| Two identities | 2 | 302 | 169–544 | 1.23 | 0.77 |
| Two identities | 5 | 261 | 163–373 | 1.36 | 0.73 |
| 200 increments | 2 | 806 | 420–1,403 | 1.48 | 0.75 |
| 200 increments | 5 | 1,246 | 854–1,621 | 1.54 | 0.78 |
| Submit and wait | 2 | 375 | 250–410 | 0.78 | 0.80 |
| Submit and wait | 5 | 377 | 260–459 | 0.79 | 0.81 |

## What the clocks measure

The [probe](idle.c) reads the process CPU clock first, then a monotonic
wall clock and the session thread's CPU clock. It reads all three in
the same order at each boundary. It uses the public R embedding API.
Each sample consists of the following intervals.

- One untimed call warms up the workload. The session sleeps for 5 ms
  to reduce carryover of CPU charges from the warmup.
- `burst` includes all 40 calls and protecting each answer. The first
  call can incur the cost of waking workers.
- `quiet` starts immediately after the last answer is protected.
  The session sleeps for 50 ms using `nanosleep()`.
- `control` covers another 50 ms sleep. Only clock reads separate the
  two intervals. The session executes no R code and services no requests
  during either sleep.
- `restart` measures a single call after both sleeps.

Linux can charge some work done by another thread to the process clock
after the call returns. The first quiet interval can include this work
as well as polling. `quiet_minus_control` subtracts corresponding clocks
within each sample to estimate the extra charge above an idle interval.
It does not isolate time spent polling. `burst_through_control` sums
the burst and both sleeps so a charge that crosses the first boundary
still counts once. Its wall time includes both sleeps.

The [summary](summary.csv) reports microseconds per interval. Wall,
process CPU, session CPU and process CPU minus session CPU are medians.
Process CPU also has an unscaled median absolute deviation and the
10th and 90th percentiles, using the closest sample to each fractional
index from zero to the sample count minus one. The clocks have different
read times and accounting precision. Small negative differences remain
in the results. The raw data keep all three clocks in nanoseconds.

## Reproduction

Run from this directory with four shared R build roots in the order
stock R 4.6.2 (`e85781e32c`), baseline, previous and candidate. The runner
creates a new output directory and compiles the probe once using
stock R's headers and library. Append `--smoke` with a separate output
directory for one round and one sample per workload.

```sh
taskset -c 0-5 python3 -B run.py output "$STOCK" "$BASE" "$OLD" "$B"
```

The [runner](run.py) reverses the process order on each of six rounds.
Every build has a serial `lapply()` control at width zero. Each threaded
build also runs at widths two and five. A fresh process for each build
and width loads that build's library and R home. OpenBLAS and OpenMP
use one thread. JIT compilation is off. The probe parses the calls
before measuring them.

Each process takes nine samples per workload. The two maps call
`identity` on two integers or increment 200 integers with a compiled
callback. The third workload submits and waits for one future per call.
Each operation returns a list. For the future control,
`lapply(1L, identity)` gives the serial reference for
`list(wait(background(identity, 1L)))`. The probe checks all 42 answers
including attributes after each sample. It checks that no work remains
pending and the caller's seed matches six draws per nonempty threaded
call or zero draws for the serial control.
