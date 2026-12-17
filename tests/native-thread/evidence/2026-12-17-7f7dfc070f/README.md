# Reading selected bindings with `mget()`

Stock R 4.6.2 (`e85781e32c`) ran `mget(keys, frame)` in the session.
The branch builds submitted one direct job and waited for it. At
`7f7dfc070f` the worker requested each symbol and binding separately.
At `de2a92d93f` the session read the selected bindings together. In the
missing case the frame lacked the first key and `ifnotfound = list(NULL)`.

## Median elapsed milliseconds per call

| Keys | First key | Stock | Before | After | Request time before | Request time after |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 512 | Present | 0.067 | 7.706 | 0.265 | 6.964 | 0.101 |
| 512 | Missing | 0.067 | 7.513 | 0.254 | 6.792 | 0.087 |
| 4,096 | Present | 0.427 | 58.606 | 0.895 | 53.582 | 0.402 |
| 4,096 | Missing | 0.424 | 58.924 | 0.821 | 53.814 | 0.335 |

The direct times include submission, session requests and collection of
the result. The two rightmost columns measure the worker's time waiting
for those requests. The session alone was fastest for these calls.

## Counts per direct job

| Keys | First key | Requests before | Requests after | Peak roots before | Peak roots after |
| ---: | --- | ---: | ---: | ---: | ---: |
| 512 | Present | 1,026 | 3 | 516 | 5 |
| 512 | Missing | 1,025 | 2 | 514 | 4 |
| 4,096 | Present | 8,194 | 3 | 4,100 | 5 |
| 4,096 | Missing | 8,193 | 2 | 4,098 | 4 |

All 14 observations per case had the same counts. A second run of all
six processes reproduced every count. The timings above use only the
original [168 observations](samples.csv).

## Reproduction

Use the [same host and build options](../2026-12-17-d7bfd60af1/README.md)
and set the three variables to the build directories in the order above.
Run from this directory.

```sh
./run.sh "$stock" "$before" "$after" rerun.csv
```

The [runner](run.sh) uses fresh processes in both directions. The
[driver](measure.R) disables JIT, sets the pool width to one and builds
a hashed environment with integer values. Each case has one warmup and
seven measured calls per process. A full GC precedes each call. The
driver checks every named result against the expected list and verifies
direct execution and an empty queue outside the timed interval.
