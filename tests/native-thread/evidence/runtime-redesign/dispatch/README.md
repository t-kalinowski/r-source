# Timing map dispatch and publication

Run from the source root with Python 3.10 or newer and a completed Linux
`--enable-R-shlib` build from this checkout. Rebuild after any runtime
change. Choose a new output directory and separate physical cores for
the coordinator and workers.

```sh
taskset -c 0-5 python3 tests/native-thread/evidence/runtime-redesign/dispatch/trace.py \
  /path/to/build /tmp/dispatch-run --widths 2 5
```

The script adds timestamp calls to temporary copies of `threads.c`,
`live.c` and `apply.c`. It links those objects and the remaining build
objects into a temporary `libR.so` and selects it only for the diagnostic
processes. It runs the quick `identity` and `increment` cases in
[`map-benchmark.R`](../../../map-benchmark.R) once per width with one
OpenMP and OpenBLAS thread. These cases run a single map at a time with
no nested work or suspensions. The recording buffer and worker timestamps
are specific to this experiment.

`calls-2.csv` gives one row per call at width two, in execution order.
`medians-2.csv` groups calls by workload, phase, admitted runners, active
runners and overlap. Other widths produce corresponding files. The script
uses the benchmark's sample and call counts to label each phase, including
the untimed `warmup` calls before `idle`, `warm` and `burst` samples.
The quick profile has just one `idle` sample per workload and width.

## Reading the intervals

All intervals are wall time in microseconds, using `CLOCK_MONOTONIC`.
They partition each call from the width lookup in `do_lapply()` through
the last session service check in `R_thread_map()`. The R wrapper,
input coercion, initial evaluation of X, checks in the benchmark and
time spent between calls fall outside this interval.

Worker intervals follow the runner that handed off its result last.
That runner may have claimed the first input. Both admission and handoff
are serialized under the pool mutex. Other workers can run concurrently
throughout the measured intervals.

`runners` counts admissions. An `active` runner evaluated at least one
input. For each active runner the trace records the start and end of its
first `R_forceAndCall()`. With multiple active runners, `overlap` gives the
duration common to all these intervals in microseconds. It is zero if
they do not intersect or only one runner ran. The summary separates
positive overlaps (`overlapping = 1`) from zeroes.

On the two-input map this distinguishes a single runner, two disjoint
calls and two overlapping calls. The interval includes argument forcing
and any preemption. On the 200-input map, runners can still overlap
during later iterations even if their first calls were disjoint.

| Column | From | To |
| --- | --- | --- |
| `prepare` | Before width lookup | Entry to `run_map()` |
| `setup` | Entry to `run_map()` | Before RNG reservation, after pool and result setup |
| `rng` | Before `R_live_reserve_rng()` | Return from that call |
| `submit` | End of reservation | Before `queue_map_locked()` |
| `wake` | Before queueing | First valid input claim |
| `late` | First valid claim | Tracked runner's first valid claim |
| `admit` | Tracked claim | Release of the pool mutex in `execute_locked()` |
| `stack` | Mutex release | Entry to `invoke_call()`, after stack and interpreter setup |
| `invoke` | Entry to `invoke_call()` | Before the runner's apply loop |
| `loop` | Before the loop | After the loop, including calls to FUN and storing answers |
| `cleanup` | Loop exit | Before `R_live_finish_job()` |
| `retire` | Before `R_live_finish_job()` | Return from that call |
| `handoff` | End of retirement | Return from `handoff_locked()` |
| `publish` | Last handoff | Before `R_live_map_finish()`, including the coordinator wake and drain |
| `release` | Before map finish | After caller cleanup and final `R_live_service()` |
| `total` | Before width lookup | After final service |

A stage includes any scheduling delays and GC pauses within it. Each
column's median is computed independently, so the medians need not sum
to the median total. The clock reads and recording can change scheduling.
Use the [ordinary benchmark](../../../map-benchmark.md) on the unmodified
build for end-to-end, CPU and idle measurements.

## Measuring the old return path

To measure the same workloads on `e898f6b99e`, pass its source checkout
and a completed shared build from that checkout to the **current** script.

```sh
taskset -c 0-5 python3 tests/native-thread/evidence/runtime-redesign/dispatch/trace.py \
  /path/to/old-build /tmp/dispatch-old --baseline-source /path/to/old-source --widths 2 5
```

This also instruments temporary copies of `eval.c` and `memory.c`. On
this revision, `prepare` starts at the width lookup in `do_thread_prepare()`.
The queue timestamp precedes dispatch, and admission precedes dequeue
in `execute_locked()`. Runners can start without claiming an input, so
`active` can be lower than `runners`. The `publish` interval ends before
setting names, and `release` ends
after the final `reap_main()`.

The baseline has three extra timings, all in microseconds. The `scan`
column sums the mark and trace of the result and preserved objects over
all runners. It is part of `retirement`, the sum of all runners' time in
`R_live_finish_job()`. The `order` column sums the coordinator's loops
placing each part's answers at their input indices after `read_result()`.
These intervals can overlap other work and are already included in
`total`. The current implementation omits the old scan and ordering loops.
