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
`medians-2.csv` groups calls by workload, phase and number of runners
that claimed inputs. Other widths produce corresponding files. The script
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
