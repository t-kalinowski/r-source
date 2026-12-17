# Fixed symbols in R apply loops

R installed the names `i` and `dots` on each apply call at `d8baa3d40c`.
At `9b363fda48` it installs both at startup. I compared the two builds
with stock R `e85781e32c` on the [same machine](../2026-12-17-d7bfd60af1/README.md).
All times below are medians in milliseconds.

## Three apply calls per iteration

One compiled function ran 512 iterations. Each iteration applied
`identity` to `1:2` with `lapply`, `vapply` and `mapply`. Stock ran
the function in the session. The two branch builds ran it as a
single direct job, including submission and the wait.

| Build | Elapsed | CPU | Requests | Of which lookups | Time in requests |
| --- | ---: | ---: | ---: | ---: | ---: |
| Stock | 4 | 4 | | | |
| Before | 23 | 23 | 1,599 | 63 | 11.37 |
| After | 11 | 10 | 63 | 63 | 1.85 |

The difference between requests and lookups fell from 1,536 to zero
in every pair of runs. The worker still looks up the functions it
calls. The request counters and duration come from `thread_info(job)`.

## Forty maps of 200 increments

| Width | Elapsed before | Elapsed after | CPU before | CPU after |
| --- | ---: | ---: | ---: | ---: |
| 1 | 3 | 3.5 | 3 | 3 |
| 2 | 11 | 9 | 20 | 17 |
| 4 | 15 | 10.5 | 44.5 | 31 |
| 8 | 26 | 18 | 106 | 75.5 |

Stock `lapply` took 3 ms of elapsed and CPU time. Width one runs
`lapply` in the session. At higher widths each direct batch uses
the same C loop with an offset and count. In a separate run I traced
`R_live_resolve` for one map at width two. Each of the eight batches
asked for `.Internal` and `[[` on both builds. Only the earlier build
also asked to install `i`. The parallel maps got faster at all three
widths, though serial mapping still took less time.

## Reproduction

With the [same build options](../2026-12-17-d7bfd60af1/README.md),
set the variables below to the build directories for stock R,
`d8baa3d40c` and `9b363fda48`. Run from this directory.

```sh
./run.sh "$stock" "$before" "$after" rerun.csv
```

The [runner](run.sh) started 18 fresh processes. Each width ran in
both build orders, with stock at the start and end. The [driver](measure.R)
disabled JIT, compiled the functions explicitly and warmed each
workload once before taking seven samples. It checked answers and pool
state outside the timed region. The [168 samples](samples.csv) include
14 per cell. Elapsed and CPU times use `proc.time()` at millisecond
resolution.
