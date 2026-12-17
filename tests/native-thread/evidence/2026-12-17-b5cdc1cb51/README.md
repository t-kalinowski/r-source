# How long do parallel map batches live?

At `b5cdc1cb51`, each batch of `mtlapply()` had a future that stayed
alive until GC. At `21929c140c` the session collects the batches and
releases them as the map returns. Both builds used the
[same split](../2026-12-17-d529f82e83/README.md).

## Forty maps of 200 increments at width four

| Evaluator | Build | Elapsed (ms) | CPU (ms) | Peak extra Ncells | Peak extra Vcells | Live tasks |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Stock `lapply` | Stock | 3 | 3 | 73,393 | 24,267 | |
| Direct | Before | 13 | 37 | 40,508 | 73,172 | 640 |
| Direct | After | 13.5 | 40 | 16,107 | 30,970 | 0 |
| Snapshot | Before | 8 | 26 | 37,148 | 83,372 | 640 |
| Snapshot | After | 8 | 27 | 13,347 | 41,770 | 0 |

The tables show medians. The [driver](measure.R) recorded
`thread_info()$live_tasks` after checking the last result, before
asking R to collect. Both builds had zero pending tasks. Before the
change every batch still had a task record. Afterward none did, at
any width. The peak columns measure increases over session heap use
at the start of the sample, using `gc(reset = TRUE)` and the next
`gc()`. These counts exclude worker heaps and C allocations.

## Elapsed milliseconds before and after

| Evaluator | Workers | Forty tiny maps | Even | Busy prefix |
| --- | ---: | ---: | ---: | ---: |
| Direct | 2 | 11 → 12 | 26 → 26 | 26 → 27 |
| Direct | 4 | 13 → 13.5 | 14 → 14 | 14 → 14 |
| Direct | 8 | 30 → 27 | 11 → 11 | 14 → 14 |
| Snapshot | 2 | 8 → 7 | 28 → 28 | 27 → 28 |
| Snapshot | 4 | 8 → 8 | 14.5 → 14 | 14 → 14 |
| Snapshot | 8 | 18 → 14 | 12 → 12 | 19 → 20 |

The last two columns each measure a single map doing 3,145,728
additions across 192 elements. The busy prefix puts all the work
in the first 48. Stock took 51 ms on both. At width four the
collector reduced session heap use with little change in elapsed
time. Tiny maps still cost more than serial `lapply`.

## Reproduction

Use the [same build options and machine](../2026-12-17-d7bfd60af1/README.md).
From this directory, set the three variables to the build directories
for stock R `e85781e32c`, `b5cdc1cb51` and `21929c140c` in that order.

```sh
./run.sh "$stock" "$before" "$after" rerun.csv
```

The [runner](run.sh) used 30 fresh processes, including stock at
the start and end and serial `mtlapply` at width one. For each mode
and width it ran the two builds in both orders. With JIT off and
the two functions compiled explicitly, each process warmed up once
per workload and measured seven samples with `proc.time()`. The
[630 observations](samples.csv) include all 14 samples per cell,
with times rounded to milliseconds.
