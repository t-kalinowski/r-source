# Reading an R environment in a direct job

At `3f274c96e9` the worker obtained the names of a shared environment,
then asked the session to install each name and read its binding. At
`426e8a6471` the session resolves all the selected names together. The
job receives one list of values and makes a shallow copy for local use.

## Median elapsed milliseconds

| Operation | Bindings | Calls per sample | Stock | Before | After |
| --- | ---: | ---: | ---: | ---: | ---: |
| `as.list(e)` | 512 | 10 | 0.20 | 74.47 | 1.82 |
| `eapply(e, identity)` | 512 | 10 | 2.00 | 79.35 | 5.43 |
| `as.list(e)` | 4,096 | 1 | 0.19 | 58.93 | 0.66 |
| `eapply(e, identity)` | 4,096 | 1 | 1.62 | 62.83 | 4.01 |

Stock R `e85781e32c` ran each call in the session. Both branch builds
submitted one direct job per call and waited for its result. With
4,096 bindings, time spent in session requests fell from 54.25 to
0.43 ms for `as.list()` and from 54.95 to 0.61 ms for `eapply()`.
Running in the session was still fastest for these two workloads.

## Counts per job

| Operation | Bindings | Requests before | Requests after | Peak roots before | Peak roots after |
| --- | ---: | ---: | ---: | ---: | ---: |
| `as.list(e)` | 512 | 1,035 | 12 | 523 | 12 |
| `eapply(e, identity)` | 512 | 1,032 | 9 | 523 | 12 |
| `as.list(e)` | 4,096 | 8,203 | 12 | 4,107 | 12 |
| `eapply(e, identity)` | 4,096 | 8,200 | 9 | 4,107 | 12 |

These counts were the same across all 14 samples in each cell.
The value list grows with the frame. Its elements can share a
single root even when the worker later retains only one element.

## Reproduction

Use the [same machine and build options](../2026-12-17-d7bfd60af1/README.md).
Set the three variables to the build directories for stock R,
`3f274c96e9` and `426e8a6471` respectively. Run from this directory.

```sh
./run.sh "$stock" "$before" "$after" rerun.csv
```

The [runner](run.sh) used six fresh processes, once in each order.
The [driver](measure.R) disabled JIT, compiled the two functions
explicitly and used a hashed environment with integer values. It ran
one warmup and seven timed samples for each combination. Elapsed time
uses `Sys.time()` for the entire sample. The result check and the
`thread_info()` counters refer to the last call in each sample.
The [raw data](samples.csv) contain all 168 samples.
