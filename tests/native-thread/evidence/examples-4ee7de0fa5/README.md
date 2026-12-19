# How the examples scale with worker count

The [homepage script](../../../../doc/native-threads-site/compare.R) runs
the same work at each width. On this six-core machine, eight workers
estimated π in 22.7 ms, 4.23 times as fast as `lapply()`. For the small
bootstrap, four workers had the lowest median. Eight came out close to
serial. For tiny maps the fastest choice was still `lapply()`.

## Median elapsed time in milliseconds

| Workload | lapply | 1 | 2 | 4 | 6 | 8 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Estimate π with mtlapply | 96.2 | 96.4 | 49.4 | 28.7 | 28.7 | 22.7 |
| Estimate π with eight futures | 96.2 | 92.7 | 49.3 | 28.7 | 29.6 | 23.0 |
| Bootstrap 200 means | 4.08 | 4.11 | 5.18 | 3.21 | 3.39 | 4.14 |
| 24 compiled loops | 62.2 | 62.0 | 50.4 | 26.2 | 21.9 | 21.6 |
| 24 loops reading a free variable | 243.3 | 240.3 | 241.7 | 124.7 | 87.1 | 91.1 |
| 40 maps of 200 increments | 3.3 | 3.3 | 8.0 | 12.2 | 20.6 | 28.8 |

The first two rows use the same eight seeds and 250,000 points per call.
With six workers at least two calls run in a second round. Each compiled
loop adds 2.5 to a running total 131,072 times. The free-variable loop
looks up the number in its enclosing environment on each addition.

## What changed

The bootstrap takes 200 samples of size 272 from `faithful$waiting`.
Every replicate still calls `set.seed(i)`, `sample()` and `mean()`.
We reran the 0.1.2 and preview images back to back on 19 December 2026
UTC. These are median elapsed milliseconds for the complete map.

| Image | lapply | 1 | 2 | 4 | 6 | 8 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 0.1.2 | 4.07 | 4.09 | 13.78 | 16.97 | 40.16 | 36.32 |
| Preview at `4ee7de0fa5` | 4.08 | 4.11 | 5.18 | 3.21 | 3.39 | 4.14 |

At eight workers the old times ranged from 27.39 to 58.64 ms. The
[original 0.1.2 measurement](../examples-0.1.2/README.md) was 55.7 ms.
The preview ranged from 3.45 to 5.19 ms at eight workers, 2.76 to 4.16
at six and 3.06 to 3.61 at four. Try several widths on your own workload.

### Why the old build slowed down

`mean()` is an S3 generic. Dispatch on these numbers looks for methods
including `mean.double`, `mean.numeric` and `mean.default`. Workers
repeatedly asked the session to look up these symbols, intern the generic
name and follow parent environments. While the session answered, other
workers queued ordinary function lookups too. Every reply woke the
waiting readers, many of whom immediately had to wait again.

The changes let a worker inspect R's existing symbol and string tables
and follow enclosing environments while the session waits. A worker
can also keep an object alive in its own table of GC roots when R has
already marked the object as shared. Every lookup still follows the
current binding. New symbols, reference count changes and evaluation of
lazy loads still go through the session. The session wakes readers
together after processing the pending requests.

### Measuring the handoffs

We used [a separate benchmark](../../bootstrap-benchmark.R) to count
the requests. Each row times 200 calls at eight workers. The smaller
cases isolate different operations and their times are not additive.
`mean.default()` is a control that skips S3 dispatch on these numeric
inputs. The actual bootstrap still uses `mean()`.

| Case | Before, ms | After, ms | Session requests before | Session requests after |
| --- | ---: | ---: | ---: | ---: |
| Set a seed | 3.40 | 1.46 | 488 | 141 |
| Seed, sample and return one value | 12.34 | 2.72 | 1,990 | 211 |
| `mean(minutes)` | 29.11 | 2.24 | 5,031 | 250 |
| `mean.default(minutes)` | 10.93 | 1.94 | 1,816 | 213 |
| Complete bootstrap | 36.74 | 3.63 | 6,739 | 248 |

Both versions recorded 14,429 shared operations per eight-worker
bootstrap. Only the subset requiring the session changed. Neither
recorded a pause for a session GC or a native call in these measurements.
The counts depend on scheduling. To measure your own map, take the
difference before and after it with no other jobs running.

```r
options(threads = 8L)
minutes <- faithful$waiting
resample <- function(i) {
    set.seed(i)
    draw <- sample(minutes, replace = TRUE)
    mean(draw)
}
invisible(mtlapply(1:200, resample))
fields <- c("requests", "session_requests")
before <- unlist(thread_info()[fields])
means <- mtlapply(1:200, resample)
unlist(thread_info()[fields]) - before
stopifnot(identical(means, lapply(1:200, resample)))
```

## Reproduce

The host ran Ubuntu 24.04 x86-64 on an Intel Core i7-8700K with six
physical cores and twelve hardware threads. No other builds or test
suites ran during timing. We used three fresh sessions per image and
alternated which image ran first. Each session ran `lapply()` first
and then widths 1, 2, 4, 6 and 8. At one, `mtlapply()` runs in the
session and futures use a single worker. Each case ran once to warm up
and five more times for measurement. The tables report medians over
15 observations. Ratios use unrounded times.

Timing includes submission and collection. It excludes startup, GC
before each repetition, checking identical results against serial R,
and calculating the final π estimate or bootstrap quantiles. The two π
examples share the same serial baseline. In the CSVs `threads = 0` means
`lapply()` in that image.

| Runtime | Image ID | Raw timings |
| --- | --- | --- |
| 0.1.2 at `0a637ae952` | `cb96772fba6a` | [1](before/run1.csv) · [2](before/run2.csv) · [3](before/run3.csv) |
| 0.1.3-pre.4ee7de0fa5 | `b224bc74c18a` | [1](run1.csv) · [2](run2.csv) · [3](run3.csv) |

With both images loaded, run from the directory containing `compare.R`.

```sh
for i in 1 2 3; do
    versions="0.1.2 0.1.3-pre.4ee7de0fa5"
    if [ "$i" = 2 ]; then versions="0.1.3-pre.4ee7de0fa5 0.1.2"; fi
    for version in $versions; do
        docker run --rm --network none -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
            --user "$(id -u):$(id -g)" -e HOME=/tmp -w /measure -v "$PWD:/measure" \
            "r-threads:$version" Rscript --vanilla compare.R "$version-run$i.csv"
    done
done
```

The separate request counts use minimal builds with the same compiler
and configure flags. The [before build](profile-before.csv) at
`894fe5bbce` adds the counters to the earlier runtime. The
[after build](profile-after.csv) is `4ee7de0fa5`. We used GCC 13,
`-g -O2` and the bundled BLAS and LAPACK with
`--enable-R-shlib --with-x=no --without-recommended-packages --with-readline=no --with-tcltk=no --without-aqua --disable-java`.
For each build we ran the following three times, alternating build order
within each width and keeping each run's output in a separate directory.

```sh
for w in 2 4 6 8; do
    Rscript --vanilla tests/native-thread/bootstrap-benchmark.R "$w" 5 > "w$w.csv"
done
```
