# Reading shared bindings while the caller runs R

The [active caller test](../2026-12-23-af6c8ed70b/busy.R) alternated
builds `af6c8ed70b` and `f0731857c0` on CPUs 0–5 of an Intel i7-8700K.
One compiled future added a constant 2,097,152 times. The session
either waited or summed a separate vector of 65,536 doubles between
calls to `resolved()`. Each cell is the median of 30 [elapsed times](readers.csv)
from six processes per build, excluding warmup.

| Input | Caller | Earlier (ms) | Direct reads (ms) |
| --- | --- | ---: | ---: |
| Argument | Wait | 40.83 | 40.78 |
| Argument | Sum | 41.42 | 41.55 |
| Free variable | Wait | 103.64 | 102.14 |
| Free variable | Sum | 199.36 | 114.46 |

With the caller summing, the free-variable loop took 42.6% less time.
Both builds counted 2,097,154 requests in that loop and sent zero to
the session. The earlier build timed every request while the caller
was active. The new build timed only the first one in each sample.
The worker releases its read slot after each lookup while the caller
is active. It can keep the slot while the caller waits.

## Reassigning the binding

The [writer test](writer.R) timed 500 assignments with a vector sum
between assignments. Each entry is the median of 12 [run statistics](writers.csv)
for five workers, excluding warmup. Times include clock overhead.

| Worker loop | Earlier median (µs) | New median (µs) | Earlier p99 (µs) | New p99 (µs) |
| --- | ---: | ---: | ---: | ---: |
| Read repeatedly | 33.14 | 17.88 | 96.58 | 37.55 |
| Read and sum | 3.34 | 3.34 | 15.86 | 7.87 |
| Read once, then loop | 3.34 | 3.34 | 3.81 | 3.81 |
| Read and sleep | 3.10 | 3.10 | 3.58 | 3.58 |

These are sample estimates. The longest individual write with five
continuous readers took 1.31 ms on the new build. The CSV also includes
one-worker runs and the mean time per assignment in a burst of 10,000.

## Repeat

Set `BEFORE` and `BUILD` to the two build directories, in revision
order. Run from the repository root on an idle Linux host.

```sh
d=tests/native-thread/evidence/2026-12-23-f0731857c0
bash "$d/compare.sh" "$BEFORE" "$BUILD" results
"$BUILD/bin/Rscript" --vanilla "$d/contention.R"
```

The separate [contention test](contention.R) checks that each reader
retains the first record through 1,025 replacements and repeated
collections, observes internally consistent records and returns the
last one. The number of intermediate reads depends on scheduling.
