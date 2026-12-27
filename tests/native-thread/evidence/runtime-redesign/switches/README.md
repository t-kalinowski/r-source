# Timing worker stack switches

Run with Python 3.10 or newer and a completed Linux `--enable-R-shlib`
build from this checkout. Choose a new output directory. Use `--source`
to specify a different checkout matching the build.

```sh
taskset -c 0-2,6-8 python3 -B tests/native-thread/evidence/runtime-redesign/switches/measure.py \
  /path/to/build /tmp/switch-run > /tmp/switch-summary.csv
```

The script uses the [dispatch trace](../dispatch/) build rules to add
timestamps to a temporary copy of `live.c` and link a disposable `libR.so`.
It checks the results of two workloads in separate R processes.

- `map.csv` covers 4,096 two-input `mtlapply(1:2, identity)` calls at
  width two. Each call admits one or two runners. Each runner enters an
  evaluation stack and exits on completion. No evaluation suspends.
- `wait.csv` covers a parent waiting on 4,096 successive
  `background(identity, i)` calls at width one. Each child needs the
  parent's worker, so every wait parks the parent and resumes it once.
  The child has its own entry and exit.

The summary reports quartiles in nanoseconds. `enter+exit` pairs transfers
for each map runner. `park+resume` pairs transfers for each parent wait,
excluding the time spent waiting. Raw rows are in execution order within
each worker. Worker times can overlap.

Each interval runs from just before `swapcontext()` to arrival on the
destination stack, including first entry on a new stack. Stack allocation,
context creation, interpreter setup, scheduling and R evaluation are
outside these intervals. Wall time includes any preemption. `clock`
measures two consecutive reads of the same monotonic clock before each
switch. The timings include clock overhead.
