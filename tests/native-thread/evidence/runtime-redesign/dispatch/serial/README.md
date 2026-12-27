# How much time can two calls to identity save?

We set `x <- 1:2` and timed `lapply(x, identity)` at `edd2341600`.
The shorter of the two `R_forceAndCall()` intervals took a median
**436 ns** when keeping the
last result and **448.5 ns** when keeping every result. Those are the
savings available from perfect overlap if each evaluation takes just as
long on a worker and the rest of the serial path is unchanged. Under
those assumptions the added cost of reserving streams, dispatching work
and returning the answer must fit within about **0.44 µs** per map to
beat `lapply()`. One worker claiming both inputs saves nothing by overlap.

The [parallel trace](../README.md) measures actual overlap on workers.
The two evaluations can take different amounts of time there. A measured
overlap longer than 436 ns on workers need not imply a larger saving
relative to serial R.

## Measured intervals

Both builds ran ordinary `lapply()` at width zero. Stock is R 4.6.2
(`e85781e32c`). The candidate is `edd2341600`. The table shows wall time
per map in the [quick benchmark](../../../../map-benchmark.R).

| Build | Phase | Ordinary µs | Traced µs | Apply ns | First ns | Second ns | Shorter ns |
|---|---|---:|---:|---:|---:|---:|---:|
| Stock | Warm | 5.722 | 5.841 | 1220.5 | 512.5 | 385.5 | 385.5 |
| Stock | Burst | 2.366 | 2.378 | 1003 | 379.5 | 374.5 | 373 |
| Stock | Drop | 2.045 | 2.196 | 936 | 373.5 | 371.5 | 371.5 |
| Stock | Keep | 2.540 | 2.686 | 951.5 | 372 | 368 | 367 |
| Candidate | Warm | 7.629 | 7.510 | 1489.5 | 654.5 | 460 | 460 |
| Candidate | Burst | 2.912 | 2.962 | 1260.5 | 465.25 | 448.5 | 442.75 |
| Candidate | Drop | 2.802 | 2.659 | 1159.25 | 450 | 436.5 | 436 |
| Candidate | Keep | 3.396 | 3.410 | 1215.75 | 486.5 | 448.5 | 448.5 |

Ordinary and traced times include the R wrapper and benchmark loop.
Warm measures one call after a warmup. Each burst runs 40 calls. Drop and
keep run 1,562 calls each, retaining the last answer or every answer.
The benchmark checks the results and the caller's random state.

The [driver](measure.py) inserts timestamps in a temporary copy of
`apply.c`. Apply covers the body of `do_lapply()`, including setup,
both evaluations and both result stores. First and second cover each
`R_forceAndCall()`, including forcing its indexed argument. Shorter
takes the minimum **within each map**, before calculating medians.
These intervals include any preemption.

The [trace buffer](trace.h) is initialized before sampling. Two adjacent
`CLOCK_MONOTONIC` reads at the end of each map gave median intervals of
13–14 ns for the phases shown. The outer benchmark uses `Sys.time()`.
Its median interval between successive calls was 1.43 µs on stock and
1.79 µs on the candidate. A burst spreads that cost over 40 maps.
The measurements include the clock costs.
Extra instructions, library layout and scheduling can also change the
timings. For instance, the candidate's traced drop run took less time
than the ordinary run. The difference between those two process
medians cannot isolate clock overhead.

## Reproduction

Use Python 3.10 or newer and two completed Linux `--enable-R-shlib`
builds. Set `stock` and `candidate` to the build directories and
`stock_source` and `candidate_source` to their respective source trees.
Run from the checkout containing this diagnostic with a new output path.

```bash
taskset -c 0-5 python3 -B \
  tests/native-thread/evidence/runtime-redesign/dispatch/serial/measure.py \
  "$stock" "$candidate" "$out" \
  --stock-source "$stock_source" --source "$candidate_source"
```

The six rounds used one logical CPU per physical core on an Intel
Core i7-8700K with GCC 13.3, `-g -O2` and one thread each for OpenMP
and OpenBLAS. Odd rounds ran stock R with its ordinary library and
then with the trace, followed by the candidate in the same order.
Even rounds reversed all four processes.

The [summary](summary.csv) reports medians and unscaled median absolute
deviations across the six process medians for each build, phase and mode.
It also includes first use and the first call after 100 ms idle.
For bursts each process contributes a median over seven per-map averages
to the end-to-end comparison and a median over 280 individual maps to
the internal comparison. The `calls` column counts maps per phase per
process. The raw traces also include 29 untimed warmups per process.
All 41,472 traced maps matched the benchmark's phase and input counts.
