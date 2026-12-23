# Comparing the same lookup path at every width

The free-variable loop took 245.67 ms in stock R and 32.85 ms with
five workers in the [main comparison](README.md). The ratio of
7.48× mixes two changes. One iteration costs less on a map worker,
and several workers can run at once. To isolate the second effect
we ran the same map machinery at every width, including one worker.

## Why is one future slower?

At `6a0df430f3`, `wait(background(lapply, ...))` times each shared
lookup, even if the worker can read the value directly. It also fills
in a request record. A map can read the binding directly after it has
permission to read the shared tables. It still counts the lookup.

We varied these steps in a single [diagnostic build](paths.patch).
Each cell gives the median elapsed milliseconds from four processes
with five samples per process. The first three columns of timings
run one `lapply()` inside a future. The last one runs a map with one
worker. All use the same compiled functions and check the answers.

| Workload | Requests | Clock | Untimed | Direct | Map |
| --- | ---: | ---: | ---: | ---: | ---: |
| π | 2,284 | 136.56 | 136.54 | 136.34 | 131.59 |
| Bootstrap | 11,804 | 5.84 | 5.47 | 5.35 | 5.38 |
| Argument loop | 184 | 60.28 | 60.58 | 60.12 | 60.36 |
| Free variable | 3,145,864 | 266.61 | 176.83 | 155.50 | 153.91 |
| Uneven work | 3,604 | 63.84 | 63.91 | 63.48 | 63.65 |
| Tiny maps | 8,160 | 6.62 | 6.46 | 6.13 | 6.46 |
| List allocation | 2,949,304 | 339.77 | 257.97 | 233.44 | 231.14 |

- **Clock** uses the regular future path, including two reads of
  `CLOCK_MONOTONIC` per request.
- **Untimed** omits those clocks. It still creates a request record.
- **Direct** also lets the future use the map's lookup path.
- **Map** uses the parallel map wrapper with the pool limited to one
  worker. Normally the width-one wrapper runs on the caller.

In the free-variable loop, removing the timers saved about 90 ms,
roughly 29 ns per request. Direct reads saved another 21 ms. The
list loop saved 82 and 25 ms respectively. None of the 1,120 timed
samples sent a request to the session or needed a joint collection.
This distinction matters when interpreting `thread_info()`. A
counted request can be as simple as reading a shared binding.

## How does one map worker compare with five?

These ratios use the one-worker map time as the numerator. They
include dispatch, work distribution, allocation and result retrieval.
The amount of work stays fixed.

| Workload | 1 ms | 2 | 3 | 4 | 5 | 5 ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| π | 131.59 | 1.90× | 2.73× | 3.49× | 4.13× | 31.84 |
| Bootstrap | 5.38 | 1.86× | 2.59× | 3.30× | 3.83× | 1.40 |
| Argument loop | 60.36 | 1.93× | 2.82× | 3.70× | 4.53× | 13.32 |
| Free variable | 153.91 | 1.94× | 2.82× | 3.75× | 4.60× | 33.43 |
| Uneven work | 63.65 | 1.93× | 2.83× | 3.72× | 4.55× | 13.99 |
| Tiny maps | 6.46 | 1.63× | 1.96× | 2.08× | 2.04× | 3.17 |
| List allocation | 231.14 | 1.94× | 2.84× | 3.58× | 4.39× | 52.64 |

For these inputs, five map workers reduced the free-variable loop
from 154 to 33 ms. The argument and uneven loops scaled similarly.
The bootstrap was faster with five workers but left less time to
amortize dispatch. The tiny maps gained little past three workers.

## Reproduction

Use a separate checkout at `6a0df430f3`, apply [paths.patch](paths.patch)
with `patch -p1` and rebuild with the same flags as in the main
comparison. Run [paths.sh](paths.sh) and [paths.R](paths.R) from the
source root.

```sh
d=tests/native-thread/evidence/2026-12-22-6a0df430f3
bash "$d/paths.sh" "$DIAGNOSTIC/bin/Rscript" > paths.csv
```

We recompiled `eval.c` and `threads.c` and linked them with the
unchanged objects. The diagnostic changes only how the R wrapper
chooses its branch at width one and which steps a future takes when
reading. The script checks the actual number of pool workers with
`thread_info()`. It reverses the order of modes and widths on
alternate rounds. [Raw timings and counters](paths.csv) include
one row per measurement. No diagnostic switch is in the installer.
