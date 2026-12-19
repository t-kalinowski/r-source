# How the examples scale with worker count

On 18 December 2026, we ran the [downloadable script](../../../../doc/native-threads-site/compare.R)
in three fresh R sessions using the 0.1.2 x86-64 Docker image built at
`0a637ae952` (`cb96772fba6a`). The host ran Ubuntu 24.04 on an Intel
Core i7-8700K with six physical cores and twelve hardware threads.

## Median elapsed time in milliseconds

| Workload | lapply | 1 | 2 | 4 | 6 | 8 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Estimate π with mtlapply | 96.5 | 96.7 | 51.7 | 29.7 | 29.4 | 24.0 |
| Estimate π with eight futures | 96.5 | 97.4 | 51.5 | 29.6 | 29.9 | 23.8 |
| Bootstrap 200 means | 4.1 | 4.1 | 13.7 | 23.5 | 29.9 | 55.7 |
| 24 compiled loops | 59.2 | 58.9 | 53.3 | 29.5 | 24.0 | 23.9 |
| 24 loops reading a free variable | 242.7 | 242.9 | 237.4 | 124.2 | 93.9 | 118.8 |
| 40 maps of 200 increments | 3.3 | 3.4 | 10.3 | 17.2 | 37.2 | 48.4 |

Each row holds the work fixed. The first two use the same eight seeds
and 250,000 random points per seed. With six workers, at least two of
the eight calls have to run in a second round. The four- and six-worker
map times overlapped (28.7–30.4 and 27.2–34.7 ms). With eight workers
the map took 22.8–26.2 ms. Both APIs returned identical results.

The bootstrap samples 272 observations from `faithful$waiting` with
replacement 200 times. With so little work in each call, running them
in parallel cost more time. The eight-worker times ranged from 33.6
to 60.6 ms. The two compiled loop examples each sum 131,072 copies of
2.5 per call. The second looks up the value in the enclosing environment
on every addition.

## How to read the numbers

The reference is `lapply()` in the same build. At one, `mtlapply()`
runs in the session and `background()` uses one worker. Speedup is the
reference median divided by the corresponding median, before rounding.
For a comparison with a separate stock R executable, see the
[matched benchmarks](../2026-12-18-e4b7e5921b/README.md).

Each session ran the reference first, then the five worker counts in
ascending order. Each case ran once to warm up, then five more times.
The table uses the median of all 15 timed samples per cell. Wall time
includes submitting calls and collecting all the results. It excludes
startup, the GC before each repetition and the check against the serial
answer. The π estimate and the quantiles are computed after collection
and are outside the timings.

[Run 1](run1.csv) · [Run 2](run2.csv) · [Run 3](run3.csv)

In the CSVs, `threads = 0` records `lapply()`. The two π examples use
the same reference, recorded once in `pi_map`.

## Reproduce

From the directory containing `compare.R`, run this with the downloaded
image loaded. The script prints times and speedups for each session.
Omit the filename to print the tables without saving any files.

```sh
for i in 1 2 3; do
    docker run --rm --network none -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
        --user "$(id -u):$(id -g)" -e HOME=/tmp -w /measure -v "$PWD:/measure" \
        r-threads:0.1.2 Rscript --vanilla compare.R "run$i.csv"
done
```
