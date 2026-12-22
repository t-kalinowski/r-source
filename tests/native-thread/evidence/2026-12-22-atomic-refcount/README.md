# Atomic reference counting in the threaded interpreter

Changing only the update path in one binary cost about 4–5% on the
list-allocation loop. The effect on the compiled addition and lookup
loops was below 1% at every width. The absolute difference for the
five-worker bootstrap was 0.003 ms. We saw no consistent increase
in the cost of the updates as the number of workers rose.

All percentages are changes in elapsed time at fixed work and worker count.
Positive means slower. The baseline is this fork at `cc33ee15e1`, before
the experiment. The measurements cover the current
heap and scheduler. The normal build is unchanged.

- **Serial** runs `lapply()` with no pool.
- **Map at 1** runs `mtlapply()` with `threads = 1`. R runs it in the caller.
- **1** runs the entire `lapply()` in one worker via `wait(background(lapply, ...))`.
  **2–5** use `mtlapply()` with the specified width. Use these columns to
  compare builds at the same width. The one-worker control also pays for
  the future.
- **π, 60 futures** always uses the number of workers shown, including one.
  Its sequential equivalent is the π map's serial column.

## Always atomic compared with the unmodified fork

| Workload | Serial | Map at 1 | 1 | 2 | 3 | 4 | 5 |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| π, map | +1.1% | +1.2% | +0.4% | +3.0% | +3.3% | +2.6% | +1.5% |
| π, 60 futures | — | — | +0.6% | +0.5% | -0.2% | +0.6% | 0.0% |
| Bootstrap | +2.2% | +2.1% | +1.1% | +0.5% | +1.0% | +1.7% | +0.8% |
| Argument loop | -3.8% | -3.8% | +1.1% | +1.6% | +0.9% | +1.3% | +1.4% |
| Free variable | -2.8% | -2.3% | -1.3% | +0.2% | +0.1% | -0.2% | +0.4% |
| Uneven work | -3.5% | -3.7% | +1.2% | +1.4% | +1.0% | +1.4% | +1.3% |
| Tiny maps | +6.0% | +5.9% | +4.1% | +2.6% | +4.8% | +1.1% | -0.2% |
| List allocation | +8.0% | +7.5% | +4.1% | +5.5% | +5.9% | +5.5% | +5.5% |

[Elapsed medians in milliseconds](summary.csv) include submission,
evaluation and collection of results. Some examples shift when the
compiler generates a different interpreter loop. The
[earlier alignment experiment](../2026-12-22-0a1e91c538/README.md)
found similar sensitivity in the argument loop.

| Workload | Serial original | Serial atomic | 5 original | 5 atomic | 5 auto |
| :--- | ---: | ---: | ---: | ---: | ---: |
| π, map | 146.175 | 147.774 | 32.129 | 32.609 | 32.871 |
| π, 60 futures | — | — | 39.381 | 39.392 | 40.190 |
| Bootstrap | 4.272 | 4.366 | 1.369 | 1.380 | 1.391 |
| Argument loop | 63.009 | 60.606 | 14.818 | 15.019 | 14.216 |
| Free variable | 230.581 | 224.192 | 36.633 | 36.777 | 35.512 |
| Uneven work | 66.212 | 63.909 | 15.555 | 15.753 | 14.981 |
| Tiny maps | 3.603 | 3.818 | 3.352 | 3.347 | 3.374 |
| List allocation | 183.725 | 198.492 | 49.557 | 52.295 | 52.031 |

## Switching atomic updates on and off in the same binary

The executable, object layout, branch sites and count loads stay the same
in this comparison. The two settings change which branch runs for an
eligible increment or decrement. One uses a locked compare-and-swap
and the other stores the new count directly.

| Workload | Serial | Map at 1 | 1 | 2 | 3 | 4 | 5 |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| π, map | -0.2% | -0.3% | +0.1% | -0.1% | -0.2% | +0.1% | -0.1% |
| π, 60 futures | — | — | -0.1% | -0.2% | +0.2% | -1.0% | -0.6% |
| Bootstrap | +2.1% | +2.2% | -0.8% | +0.1% | +0.1% | -0.7% | -0.2% |
| Argument loop | 0.0% | -0.1% | -0.2% | +0.1% | -0.6% | +0.3% | 0.0% |
| Free variable | -0.3% | -0.2% | 0.0% | 0.0% | -0.4% | +0.2% | +0.1% |
| Uneven work | +0.2% | +0.3% | 0.0% | +0.3% | -0.2% | +0.5% | +0.2% |
| Tiny maps | +4.3% | +4.2% | +1.4% | +0.3% | +1.5% | +1.6% | +1.9% |
| List allocation | +5.1% | +5.0% | +3.6% | +3.8% | +4.6% | +4.3% | +3.9% |

For example, the serial argument loop ran 3.8% faster after rebuilding,
but switching the same binary from ordinary updates to atomic ones
changed 61.266 ms to 61.297 ms. The rebuild alone would give a misleading
estimate of the cost of the instructions.

The allocation case was slower in 34 of the 36 pairs across serial
execution and one to five workers. At five workers the median changed
from 50.16 to 52.13 ms, with individual process pairs ranging from
−14.9% to +17.3%. At three workers all six pairs fell between +4.2%
and +5.1%. Dropping the first timed call from each process moved the
same-binary estimates by a median of 0.07 percentage points across
the 54 cells, and by at most 0.69 points.

## Enabling atomics only when jobs are outstanding

The automatic build enables atomic updates before the first job is
queued. It resumes ordinary updates after the last result has been
processed. This table compares the full change with the unmodified fork.
It includes the mode test and any differences in generated code.

| Workload | Serial | Map at 1 | 1 | 2 | 3 | 4 | 5 |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| π, map | +1.1% | +0.3% | +0.5% | +3.0% | +3.6% | +2.2% | +2.3% |
| π, 60 futures | — | — | +0.9% | +0.7% | +0.5% | +1.5% | +2.1% |
| Bootstrap | +4.0% | +3.4% | +1.5% | +1.4% | +1.7% | +2.3% | +1.6% |
| Argument loop | -2.7% | -3.0% | -3.9% | -4.2% | -4.0% | -4.0% | -4.1% |
| Free variable | -3.9% | -4.1% | -3.9% | -2.9% | -2.9% | -3.0% | -3.1% |
| Uneven work | -2.7% | -2.9% | -3.8% | -3.9% | -4.0% | -3.7% | -3.7% |
| Tiny maps | +2.9% | +2.9% | +5.8% | +6.0% | +5.5% | +3.2% | +0.7% |
| List allocation | +1.9% | +1.8% | +5.2% | +5.2% | +5.1% | +5.0% | +5.0% |

## How often does a count actually change?

The [separate instrumented build](counted.patch) recorded successful
increments and decrements over a whole workload, including the caller
and any workers. Each entry is the median of three runs with atomic
updates enabled. Initializing an object, marking it non-mutable, skipping
a saturated count and reading a count are outside these totals.

| Workload | Serial | Map at 1 | 1 worker | 5 workers |
| :--- | ---: | ---: | ---: | ---: |
| π, map | 15,257 | 15,265 | 9,107 | 9,241 |
| π, 60 futures | — | — | 15,060 | 15,060 |
| Bootstrap | 76,877 | 76,885 | 51,566 | 51,949 |
| Argument loop | 2,674 | 2,684 | 2,357 | 2,348 |
| Free variable | 1,881 | 1,891 | 1,726 | 1,861 |
| Uneven work | 51,694 | 51,704 | 43,397 | 42,956 |
| Tiny maps | 130,922 | 131,242 | 134,562 | 152,882 |
| List allocation | 7,866,379 | 7,866,389 | 7,866,226 | 7,866,373 |

In a [separate loop experiment](loop-counts.csv), we held the number
of calls at 60 and increased each loop from 64 to 52,428 iterations.
With this measurement wrapper the serial counts stayed at 2,676 for
the argument and 1,883 for the free variable. The five-worker totals also
stayed close, varying slightly with how inputs were distributed.
The additions themselves incurred no per-iteration reference updates.

The [324 counter observations](counts.csv) include both automatic and
always-on operation. There were no retries in 293,117,919 compare-and-swap
attempts. Workers still see borrowed values as saturated. These numbers
cannot predict contention if multiple interpreters begin updating the
same unsaturated counts on a shared heap.

## The earlier serial workloads

We also ran [baseline.R](../../baseline.R) before starting the pool.
Each entry uses 14 timed calls from two processes pinned to CPU 3,
with the order reversed on the second pass. All [350 results](serial.csv)
matched. Times are milliseconds. Both change columns use the original
fork as the reference. The final column uses the single-binary control.

| Workload | Original ms | Atomic ms | Auto ms | Atomic change | Auto change | On vs off |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| Arithmetic with remainder | 311 | 336.5 | 339.5 | +8.2% | +9.2% | +2.4% |
| Closures | 292.5 | 306 | 299.5 | +4.6% | +2.4% | +6.0% |
| Vector allocations | 226 | 242 | 226 | +7.1% | 0.0% | +3.8% |
| Vector math | 224 | 221 | 231 | -1.3% | +3.1% | +0.7% |
| Environment lookup | 171 | 174 | 172 | +1.8% | +0.6% | +0.6% |

The [counts for the earlier cases](baseline-counts.csv) explain an
important difference between the loops. The `s + (i %% 97L)` loop
made 6,000,016 updates for 3 million iterations. The closure workload
made 10.5 million updates, and vector allocations made 7 million.
Whole-vector arithmetic made just 23. The automatic build used no
locked reference updates on these serial calls, yet the remainder loop
still slowed down. Switching off the locks leaves the mode check and
the changed machine code in place.

## The earlier workloads on one to five workers

We split [shorter versions of the same loops](split.R) into 60 calls.
Each call starts its sequence at one. The serial column runs all 60
calls via `lapply()`. This keeps the work constant across widths within
this table. The earlier single-call measurements use different totals.
Each cell uses 20 timings per setting from four processes, alternating
the order of the runs. All [2,400 samples](split.csv) matched the
expected results.

| Atomic on vs off in one binary | Serial | 1 | 2 | 3 | 4 | 5 |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| Arithmetic with remainder | +1.9% | +1.2% | +2.2% | +2.5% | +2.1% | +2.0% |
| Closures | +5.3% | +1.4% | +0.9% | +2.2% | +2.2% | +2.7% |
| Vector allocations | +4.2% | -3.3% | -3.4% | -3.5% | -3.1% | -2.7% |
| Vector math | -0.1% | +0.4% | +1.0% | +0.2% | +0.1% | -0.4% |
| Environment lookup | -0.1% | -0.1% | -0.3% | -0.9% | +0.2% | -0.1% |

| Always atomic vs original fork | Serial | 1 | 2 | 3 | 4 | 5 |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: |
| Arithmetic with remainder | +7.1% | +2.7% | +4.8% | +4.8% | +4.6% | +4.4% |
| Closures | +5.8% | -3.3% | -1.5% | -1.1% | -1.4% | -0.9% |
| Vector allocations | +6.5% | -1.8% | +0.2% | -0.6% | -0.5% | -0.7% |
| Vector math | +2.7% | +3.0% | +4.8% | +9.4% | +11.7% | +16.7% |
| Environment lookup | +1.1% | +1.3% | +2.8% | +2.6% | +1.9% | +2.2% |

Vector math at five workers showed the largest difference between
builds. The [counter run](split-counts.csv) recorded 2,264 updates for
1.2 million elements, including all the calls and result collection.
The remainder loop made 1.50 million updates and closures made 2.53 million.

We [repeated vector math alone](vectors.R) on five workers with
[48 timings per setting and size](vectors.csv). With 20,000 elements
per call the rebuild took 12.4% longer (8.301 to 9.331 ms). Switching
atomics on in the same executable changed 8.633 to 8.629 ms. At 80,000
elements the differences were +3.3% and +0.1% respectively. The build
difference is reproducible. These measurements do not establish its
cause or show a comparable cost from executing atomic updates.

## How we measured

We used Ubuntu 24.04.5 x86-64, GCC 13.3 at `-g -O2`, the bundled BLAS,
and an Intel Core i7-8700K. We limited each process to CPUs 0–5,
one hardware thread on each of six physical cores. The session and the
workers could move among those CPUs. OpenMP and OpenBLAS were limited to
one thread. The timed processes ran one at a time after compilation
and test runs finished.

The [main driver](measure.R) loads the functions from the
[homepage examples](../../../../doc/native-threads-site/compare.R)
and the list allocation loop from the [guide benchmark](../../shared-benchmark.R).
The simulation uses 60 calls with 50,000 points each. The bootstrap
resamples 272 observations 200 times. The argument and free-variable
loops do 60 calls of 52,428 additions. The uneven workload adds 1,140
short calls. The tiny workload includes 40 maps of 200 calls in each sample.
The allocation loop builds 60 × 16,384 two-element lists.

The [runner](run.py) rotates the five settings in three orders and their
reverses. Each setting and width has six fresh R processes. Each process
runs one warmup and five timed calls per workload, invoking `gc()` before
each sample outside the timer. The [8,100 timings](samples.csv) give
30 samples per cell. Each reported change is the ratio of the pooled
medians minus one, in percent. [summary.csv](summary.csv) also reports
the extremes of the six changes between paired process medians for the
same binary and how many pairs were slower.

The driver checked the loaded `libR.so`, worker count, lack of pending
jobs, and results against `lapply()`. All processes returned the same
serialized reference answers. The always-atomic build and the automatic
build each passed all 125 checks in [the native thread suite](../../run.sh).
Their installed headers matched the original.

## What changed in the experimental builds

1. [atomic.patch](atomic.patch) makes the 16-bit count addressable
   at its original offset in the eight-byte header. Loads, saturation
   stores and compare-and-swap use relaxed ordering. The retry loop
   preserves saturation and avoids decrementing zero. Object publication
   still uses the existing synchronization.
2. [switch.patch](switch.patch) adds a flag tested only when an update
   would occur. `auto` follows the outstanding job count. `on` and `off`
   hold the flag constant. The `off` path uses a relaxed load and a
   separate relaxed store. On this CPU these become ordinary loads and
   stores. Both `atomic` and `on` use `lock cmpxchg` for count updates.
3. [counted.patch](counted.patch) adds instrumentation to a separate
   build, with [read-counts.c](read-counts.c) delimiting the region.
   No instrumentation was used for wall-clock measurements.

To reproduce from the repository root on the same CPU layout, build
in a fresh directory and run the studies sequentially.

```sh
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 TZ=UTC
study=tests/native-thread/evidence/2026-12-22-atomic-refcount
out=$(mktemp -d)
bash "$study/build.sh" "$out"
python3 "$study/run.py" "$out" --counts
python3 "$study/run.py" "$out"
R_REFCOUNT_STUDY=on taskset -c 0-5 "$out/counted/bin/Rscript" --vanilla "$study/loop-counts.R" "$out" "$study/split.R"
python3 "$study/serial.py" "$out"
python3 "$study/split.py" "$out"
"$out/original/bin/Rscript" --vanilla "$study/summarize.R" "$out"
```

The [build script](build.sh) exports the pinned revision into separate
source directories, leaving the checkout untouched. The
[summary script](summarize.R) writes the compact records to `$out/report`.
The [serial driver](serial.py), [supplementary driver](split.py) and
[loop probe](loop-counts.R) write their CSV files directly in `$out`.
