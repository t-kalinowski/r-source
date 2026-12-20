# How the examples scale with worker count

On a six-core i7-8700K the simulation ran **4.23×** as fast with
eight workers as with `lapply()`. The small bootstrap ran **2.04×**
as fast. `lapply()` won for a function that only adds one to its input.

## Median elapsed time in milliseconds

| Workload | lapply | 1 | 2 | 4 | 6 | 8 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Estimate π with mtlapply | 97.6 | 97.8 | 50.0 | 29.1 | 29.0 | 23.1 |
| Estimate π with eight futures | 97.6 | 94.7 | 50.0 | 28.9 | 29.2 | 23.1 |
| Bootstrap 200 means | 4.16 | 4.09 | 4.40 | 2.58 | 2.04 | 2.04 |
| 24 compiled loops | 67.9 | 67.6 | 48.4 | 25.2 | 20.6 | 19.0 |
| 24 loops reading a free variable | 247.3 | 248.1 | 165.7 | 85.5 | 58.7 | 67.4 |
| 40 maps of 200 increments | 3.4 | 3.4 | 7.4 | 7.1 | 9.7 | 11.1 |

The two π examples use the same eight seeds and 250,000 points per
call. With six workers at least two calls run in a second round.
Both loops add 2.5 to a running total 131,072 times. One takes the
number as an argument. The other looks it up in the enclosing
environment on each addition.

## What changed

Each of the 200 bootstrap replicates calls `set.seed(i)`, samples
272 values from `faithful$waiting` with replacement and calls `mean()`.
These are milliseconds for the whole map, including result collection.

| Build | lapply | 1 | 2 | 4 | 6 | 8 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 0.1.2 | 4.14 | 4.23 | 13.55 | 16.93 | 40.87 | 58.85 |
| `8f93a531c6` | 4.09 | 4.07 | 4.48 | 2.56 | 2.02 | 2.04 |
| `668a9d7600` | 4.16 | 4.09 | 4.40 | 2.58 | 2.04 | 2.04 |

The [earlier changes](../examples-8f93a531c6/README.md#why-readers-were-waiting)
let workers read the same environment concurrently. Each use of a name
walks the actual bindings, with no per-lookup mutex or cache of answers.
Workers keep the objects they have used alive. A successful map can
wake the session just once when the last batch finishes.

### Why a serial run hid the remaining bottleneck

The comparison script calls `lapply()` first to check results.
This also initializes S3 dispatch for `mean()`. To measure what a user
running only `mtlapply()` sees, we started a fresh R process, ran one
map and five repeats, called `lapply()`, then ran five more maps.
The script checked every result against the serial reference.

| Eight workers | First map | Next five | Five after lapply |
| --- | ---: | ---: | ---: |
| `8f93a531c6`, elapsed ms | 11.86 | 9.96 | 2.13 |
| `8f93a531c6`, sent to session | 1,913 | 1,734 | 0 |
| `668a9d7600`, elapsed ms | 3.76 | 2.19 | 2.10 |
| `668a9d7600`, sent to session | 85 | 0 | 0 |

The table shows medians across three sessions per build, giving three
first maps and 15 repeats in each phase. The first map includes worker
startup. The number sent to the session depends on scheduling.
See [all widths and individual maps](first.csv).

The earlier build asked the session to follow a delayed S3 registration
on every call to `mean()`. Those 200 requests woke the session. While
it was running, ordinary reads also joined the queue. Running `mean()`
in the session first hid this problem from the benchmark.

Workers can now follow the registration directly to the method's
binding. Each call looks again, so replacing the method is visible.
[The S3 test](../../live-s3.R) checks the result after a replacement.
In six fresh processes, the first map loaded `set.seed`, `sample`,
`sample.int`, `mean` and `mean.default`, and installed symbols for
`mean.double` and `mean.numeric`. Those loads and installations
change session state. Several workers can ask about the same name.

### What the counters measure

`thread_info()$requests` counts operations involving session data,
including reads workers handle themselves. `session_requests` counts
the subset actually sent to the session. In a fresh R session with
no other jobs running, try the following.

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

Across [100 consecutive repeats](operations.csv) before any serial
reference run, the previous build sent 75,595 of 1,442,900 operations
to the session, between 200 and 1,628 per map. The new build sent zero.
Both looked up the same number of names.

| Operation | Per repeat with eight workers |
| --- | ---: |
| Find a function along the environment chain | 10,829 |
| Check one frame for a binding | 2,200 |
| Probe for an existing symbol | 600 |
| Follow a parent environment | 400 |
| Read the value of `minutes` | 200 |
| Find an existing interned string | 200 |
| **Total** | **14,429** |

Separate minimal builds counted each kind of operation at
`R_live_request`. The [counts by operation](modes.csv) come from
processes that ran either one map or 101 maps. Sum the three paths
for each operation before subtracting the one-map total and dividing
by 100. The first map had 400 extra function lookups and eight extra
symbol probes. The timing tables use uninstrumented Ubuntu packages.

### How much do sampling and dispatch cost?

Each row times a separate map of 200 inputs. The times do not add up
to a total. The `mean.default()` controls skip S3 dispatch on these
numeric inputs. The examples on the homepage use `mean()`.

| Eight workers | Median ms | Requests | Sent to session |
| --- | ---: | ---: | ---: |
| Identity | 0.40 | 229 | 0 |
| Set the seed | 0.59 | 1,029 | 0 |
| Seed, sample and return one value | 1.56 | 6,029 | 0 |
| `mean(minutes)` | 0.75 | 8,829 | 0 |
| `mean.default(minutes)` | 0.66 | 5,229 | 0 |
| Bootstrap with `mean()` | 2.06 | 14,429 | 0 |
| Bootstrap with `mean.default()` | 1.91 | 10,829 | 0 |

## How much work goes into one resample?

In serial R, one small resample takes about 21 microseconds.
With so little work, scheduling batches, looking up names and
returning results can cost more than the time saved by parallelism.
Two workers took longer than `lapply()` for the original sample.
We varied the number of replicates and the size of each sample
separately. Repeating the 272 observations with `rep.int()` before
timing increases the work without adding statistical information.
The first row repeats the homepage experiment in a separate process.

| Resamples × observations | lapply | 1 | 2 | 4 | 6 | 8 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 200 × 272 | 4.16 | 4.12 | 4.59 | 2.66 | 2.08 | 2.10 |
| 200 × 1,088 | 10.56 | 10.54 | 7.87 | 4.43 | 3.35 | 3.09 |
| 200 × 4,352 | 34.65 | 34.84 | 21.53 | 11.86 | 8.58 | 7.69 |
| 200 × 17,408 | 143.79 | 144.12 | 76.88 | 41.64 | 29.65 | 26.29 |
| 2,000 × 272 | 41.30 | 41.24 | 42.17 | 22.28 | 15.94 | 15.02 |

With eight workers, drawing ten times as many small samples gave a
2.75× speedup. Increasing the size of each sample to 17,408 gave
a 5.47× speedup. For a fixed number of replicates the lookup
count stayed the same as the samples grew. The small map used about
13 ms of summed CPU time across threads versus 4 ms serial. For the
largest samples those times were 190 and 144 ms.

## Futures and the foreground session

The [same future](idle-profile.R) added a free variable 4,096 times,
making 12,292 lookups with the JIT disabled. We changed what the caller
did while the future ran. Each row shows the median of seven trials
after warmup. The timer includes the host callback or polling interval.

| Caller | Earlier ms | Current ms | Earlier sent to session | Current sent to session |
| --- | ---: | ---: | ---: | ---: |
| `wait(job)` | 2.79 | 2.82 | 0 | 0 |
| Native host waiting for events | 147.51 | 2.83 | 12,292 | 0 |
| `Sys.sleep(0.001)` between checks | 67.58 | 3.42 | 12,292 | 5 |
| R loop calling `thread_poll()` | 74.82 | 74.40 | 12,292 | 12,292 |

The [earlier build](previous-idle.csv) here was `8a5f4231b8`, which
already had the S3 change. In [the current build](idle.csv), the worker
can also read directly while a cooperating native host or the console
waits for events. Some reads can still queue before the caller starts
waiting or between waits. A tight R loop keeps the session active.
Its lookups still queue. Use `wait(job)` when the caller has no other
work to do.

To repeat the host experiment, install the
[`threadpolicy` fixture](../../fixtures/threadpolicy/) with stock R 4.6.2.
Include its library in `R_LIBS` when running `idle-profile.R` with
the preview's `Rscript --vanilla`.

## Serial control

We also ran [serial code](serial.R) before initializing a pool, pinning
each process to the same logical CPU. Each cell is the median of 40
measurements in eight fresh processes. The build order rotated in each
round. Stock R here is Posit's R 4.6.2 build for Ubuntu 24.04.

| Median ms | Stock R | 0.1.2 | `8f93a531c6` | `668a9d7600` |
| --- | ---: | ---: | ---: | ---: |
| Loop with an argument | 65.85 | 58.97 | 69.00 | 67.97 |
| Loop with a free variable | 246.42 | 246.20 | 242.30 | 246.65 |
| Bootstrap | 3.80 | 4.07 | 4.09 | 4.10 |

The serial bootstrap took about 8% longer in the preview than in stock R.
The builds differ in configuration and executable layout.
[An earlier experiment](../examples-8f93a531c6/README.md#serial-loop-control)
showed how sensitive the compiled loop is to the evaluator's address.
See [the individual observations](serial.csv).

## Reproduce

On 20 December 2026 we ran three fresh sessions per build on Ubuntu
24.04 x86-64, Intel Core i7-8700K with six cores and twelve hardware
threads. Builds and test suites had finished. The three orders were
A B C, B C A and C A B.

| Build | Docker image ID | Raw observations |
| --- | --- | --- |
| A · 0.1.2 | `cb96772fba6a` | [1](before/run1.csv) · [2](before/run2.csv) · [3](before/run3.csv) |
| B · 0.1.3-pre.8f93a531c6 | `4fdd2a285be0` | [1](previous/run1.csv) · [2](previous/run2.csv) · [3](previous/run3.csv) |
| C · 0.1.3-pre.668a9d7600 | `d188f14d023f` | [1](run1.csv) · [2](run2.csv) · [3](run3.csv) |

The [comparison](../../../../doc/native-threads-site/compare.R),
[sizing experiment](../../bootstrap-scaling.R) and
[component profiles](../../bootstrap-benchmark.R) used a warmup and
five measurements per setting in each session. Timings exclude R
startup, a GC before each measurement and checks of the results.
Speedups divide unrounded medians. Zero in the CSV files denotes
`lapply()`. At one thread, `mtlapply()` runs in the session and futures
use one worker. The [first-use script](../../bootstrap-first.R)
runs in its own process at each width.

To try one round with the installed preview, run these commands from
the root of the source tree with its `Rscript` on your path.

```sh
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
Rscript --vanilla doc/native-threads-site/compare.R
Rscript --vanilla tests/native-thread/bootstrap-scaling.R
for w in 0 1 2 4 6 8
do
    Rscript --vanilla tests/native-thread/bootstrap-benchmark.R "$w" 5
done
for w in 2 4 6 8
do
    Rscript --vanilla tests/native-thread/bootstrap-first.R "$w"
done
```

[Sizing run 1](scaling1.csv) · [Run 2](scaling2.csv) · [Run 3](scaling3.csv) ·
[Component profiles](profile.csv). The second sizing run reversed
the worker counts. The homepage uses `compare.R` for the original
example and the sizing experiment for the three larger inputs.
