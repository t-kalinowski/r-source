# How the examples scale with worker count

At eight workers, estimating π took 23.1 ms versus 98.1 ms with
`lapply()` in the same R build. Bootstrapping 200 means took 2.02 ms
versus 4.07 ms. For a map that just added one to each input,
`lapply()` was still fastest. These are medians of 15 measurements
on a six-core i7-8700K.

## Median elapsed time in milliseconds

| Workload | lapply | 1 | 2 | 4 | 6 | 8 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Estimate π with mtlapply | 98.1 | 97.1 | 49.9 | 29.2 | 29.4 | 23.1 |
| Estimate π with eight futures | 98.1 | 94.3 | 50.0 | 29.0 | 30.0 | 23.5 |
| Bootstrap 200 means | 4.07 | 4.14 | 4.37 | 2.56 | 2.03 | 2.02 |
| 24 compiled loops | 69.3 | 69.0 | 50.6 | 26.3 | 21.0 | 20.6 |
| 24 loops reading a free variable | 247.6 | 242.6 | 172.2 | 89.1 | 61.0 | 67.9 |
| 40 maps of 200 increments | 3.3 | 3.4 | 7.3 | 8.0 | 10.2 | 11.5 |

The first two rows use the same eight seeds and 250,000 points per call.
With six workers at least two calls run in a second round. The compiled
loops add 2.5 to a running total 131,072 times. The first version takes
the number as an argument. The second looks it up in an enclosing
environment at every addition.

## What changed

Each of the 200 replicates calls `set.seed(i)`, draws a sample of 272
values from `faithful$waiting` with replacement, then calls `mean()`.
We ran the same script on all three builds. Here are the elapsed
milliseconds for the whole map.

| Build | lapply | 1 | 2 | 4 | 6 | 8 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 0.1.2 | 4.06 | 4.11 | 13.73 | 17.57 | 32.27 | 58.40 |
| Preview at `4ee7de0fa5` | 4.16 | 4.11 | 5.14 | 3.33 | 3.50 | 4.25 |
| Preview at `8f93a531c6` | 4.07 | 4.14 | 4.37 | 2.56 | 2.03 | 2.02 |

The eight-worker times ranged from 41.41 to 60.72 ms in 0.1.2, from
3.74 to 4.98 ms in the first preview and from 1.97 to 2.10 ms in
the latest one. At six workers the latest range was 2.00 to 2.46 ms.
The difference between six and eight was small on this machine.

Other workloads behaved differently. At eight workers the loop with a
free variable fell from 116.53 to 67.90 ms across these builds. The
serial loop with a supplied argument took **longer** in this run, 69.33
ms versus 58.62 ms in 0.1.2. A [separate check](#serial-loop-control)
reproduced that difference just by moving the evaluator in memory.

## Why the small bootstrap still scales less than the simulation

With `lapply()`, one replicate takes about 20 microseconds. The worker
still has to evaluate the R code, find functions and methods, keep the
objects alive and return results to the caller. At eight workers even a
map of `identity` over 200 inputs took 0.39 ms. On a job this small,
those costs matter.

We varied the amount of work in each replicate separately from the
number of replicates. To make larger inputs, the experiment repeats the
original 272 observations with `rep.int()` before timing. Repetition
adds no statistical information. The first row is a separate measurement
of the original example.

| Resamples × observations | lapply | 1 | 2 | 4 | 6 | 8 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 200 × 272 | 4.14 | 4.08 | 4.58 | 2.66 | 2.07 | 2.14 |
| 200 × 1,088 | 10.17 | 10.15 | 7.83 | 4.44 | 3.35 | 3.11 |
| 200 × 4,352 | 34.42 | 34.40 | 21.60 | 11.90 | 8.63 | 7.72 |
| 200 × 17,408 | 143.06 | 142.87 | 77.33 | 41.76 | 29.75 | 26.33 |
| 2,000 × 272 | 41.05 | 40.83 | 41.76 | 22.31 | 15.75 | 14.68 |

With eight workers, taking ten times as many small samples gave a
2.80× speedup. Keeping 200 replicates and increasing the size of each
sample to 17,408 gave a 5.43× speedup. The number of lookups stayed the
same as the sample size grew. More of the time went into drawing and
averaging the numbers. In the sizing experiment the small map used
about 13 ms of summed CPU time across threads versus 4 ms serial. For
the largest inputs the corresponding times were 190 and 143 ms.

## Why readers were waiting

The old map woke the session to find existing names during S3 dispatch
in `mean()`. A worker could handle some ordinary reads itself while
the session slept. Waking the session for those other operations meant
even the ordinary reads started queuing. This got worse as more workers
tried to wake and wait for the same thread.

The [first change](../examples-4ee7de0fa5/README.md#what-changed)
let workers probe existing symbols, interned strings and parent
environments. One obstacle remained. The session was still waking as
batches finished, and it was still involved the first time a job used a
value whose reference count needed to change. In a separate diagnostic
build of that preview, 100 eight-worker maps sent 32,674 requests to
the session. In 32,635 cases the session was running when a worker tried
to read. Just 39 requests reached it because a direct read was insufficient.

Now R starts the batches together. While the session waits, each worker
can walk the actual environment chain on every use, with no per-read
mutex and no saved answer for a name. Even the first read of a value
can stay on that worker. It records the object as a GC root. When the
session needs to resume, it waits for readers to reach a checkpoint,
park or finish, then marks the newly borrowed objects as shared. A
successful map normally wakes the session once at the end. Warnings,
errors and writes can wake it earlier.

For example, if a worker already holds the value of `minutes`, a later
assignment can replace the binding. The first value stays alive. The
next use of `minutes` looks up the binding again. The session can still
be needed if it is running unrelated code during a future, if a new
symbol needs to be installed, or if a package function needs to be
loaded. Shared active bindings remain unsupported.

### What the counters mean

`requests` counts operations involving session-owned state. The subset
that workers actually sent to the session appears in `session_requests`.
For these warmed maps at eight workers, the counts were
14,429 and zero. There were no session GC pauses or native-call pauses
in this case.

| What the worker did | Count for 200 resamples |
| --- | ---: |
| Look up a function along the environment chain | 10,829 |
| Check one frame for a binding | 2,200 |
| Probe for an existing symbol | 600 |
| Follow a parent environment | 400 |
| Look up the value of `minutes` | 200 |
| Find an existing interned string | 200 |
| **Total** | **14,429** |

A separate build counted each operation at `R_live_request` by mode.
The first map had eight additional symbol probes. The next 100 maps had
the same breakdown above. For example, method dispatch checks names
including `mean.double`, `mean.numeric` and `mean.default`. The count
measures work done by the interpreter. It does not count copies of the
input vector.

To check the public counters, run the following in a fresh session with
no other jobs running.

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

### Component timings

These controls isolate parts of the work. The times do not add up to
a total. `mean.default()` skips S3 dispatch on these numeric inputs.
The published bootstrap uses `mean()` throughout.

| Map over 200 inputs with eight workers | Median ms | Requests | Sent to session |
| --- | ---: | ---: | ---: |
| Identity | 0.39 | 229 | 0 |
| Set the seed | 0.58 | 1,029 | 0 |
| Seed, sample and return one value | 1.54 | 6,029 | 0 |
| `mean(minutes)` | 0.76 | 8,829 | 0 |
| `mean.default(minutes)` | 0.66 | 5,229 | 0 |
| Complete bootstrap | 1.99 | 14,429 | 0 |
| Bootstrap with `mean.default()` | 1.86 | 10,829 | 0 |

## Serial loop control

We ran [the two loops and bootstrap](serial.R) before creating any
workers. We pinned each process to CPU 2 and rotated the order of four
builds across eight rounds. Each fresh process ran one warmup and five
timed repetitions. Here are the medians of [40 observations](serial.csv)
per cell in milliseconds. Stock is Posit's R 4.6.2 for Ubuntu 24.04.
Its build settings differ from the fork.

| Workload | Stock R | 0.1.2 | `4ee7de0fa5` | `8f93a531c6` |
| --- | ---: | ---: | ---: | ---: |
| Compiled loops with an argument | 65.77 | 59.08 | 62.19 | 69.13 |
| Compiled loops with a free variable | 246.14 | 243.98 | 242.90 | 242.67 |
| Bootstrap | 3.77 | 4.12 | 4.12 | 4.12 |

In a second experiment we kept the object files from `8f93a531c6`
and relinked `libR.so` with different amounts of empty space before
`eval.o`. We checked the loaded library in each process. Each layout
ran [the same loop](position.R) in two fresh sessions with five timed
runs after warmup. The second pass reversed the order of the layouts.

Moving the code by just 16 bytes changed the median from 69.39 to
59.10 ms. Matching the page offsets of `Rf_eval` in 0.1.2 and the
first preview took 58.75 and 61.93 ms respectively. On this machine,
code placement alone can explain the size of the difference. No
experimental padding is present in the distributed build.
See [all ten layouts](position.csv). The `gap` column is in bytes.

## Reproduce

On 19 December 2026 UTC we ran three fresh sessions per build on
Ubuntu 24.04 x86-64, Intel Core i7-8700K with six physical cores and
twelve hardware threads. The builds and test suites finished before
timing. We rotated which build ran first. The three orders were A B C,
B C A and C A B.

| Image | Docker image ID | Raw observations |
| --- | --- | --- |
| A · 0.1.2 | `cb96772fba6a` | [1](before/run1.csv) · [2](before/run2.csv) · [3](before/run3.csv) |
| B · 0.1.3-pre.4ee7de0fa5 | `b224bc74c18a` | [1](previous/run1.csv) · [2](previous/run2.csv) · [3](previous/run3.csv) |
| C · 0.1.3-pre.8f93a531c6 | `4fdd2a285be0` | [1](run1.csv) · [2](run2.csv) · [3](run3.csv) |

For each image and round we ran [compare.R](../../../../doc/native-threads-site/compare.R).
The timing includes submission and collection. It excludes R startup,
an explicit GC before each measurement, comparison with serial results,
and the final calculation of the π estimate or bootstrap quantiles.
Each case had a warmup followed by five timed runs. The tables use the
median of all 15 observations per setting. Speedups use unrounded times.
Zero in the CSVs means `lapply()`. At one thread, `mtlapply()` runs in
the session and futures use a single worker.

After each round we used image C to run
[bootstrap-scaling.R](../../bootstrap-scaling.R) once and
[bootstrap-benchmark.R](../../bootstrap-benchmark.R) in a fresh session
at each width. The second run of the sizing experiment reversed the
order of the worker counts. The selector on the homepage uses
`compare.R` for the original example and the sizing experiment for the
three larger ones.

To repeat with the three images already loaded, run this shell script
from the root of the source tree. To measure just one installation,
run either of the first two R scripts directly with `Rscript --vanilla`
and no additional arguments.

```bash
set -eu
out=$(mktemp -d)
cp doc/native-threads-site/compare.R tests/native-thread/bootstrap-{scaling,benchmark}.R "$out"
cd "$out"
measure() {
    local image=$1
    shift
    docker run --rm --network none -e OMP_NUM_THREADS=1 -e OPENBLAS_NUM_THREADS=1 \
        --user "$(id -u):$(id -g)" -e HOME=/tmp -w /measure -v "$PWD:/measure" \
        "r-threads:$image" Rscript --vanilla "$@"
}
versions=(0.1.2 0.1.3-pre.4ee7de0fa5 0.1.3-pre.8f93a531c6)
for i in 1 2 3; do
    for offset in 0 1 2; do
        image=${versions[$(( (i - 1 + offset) % 3 ))]}
        measure "$image" compare.R "$image-run$i.csv"
    done
    measure "${versions[2]}" bootstrap-scaling.R "$i" "scaling$i.csv"
    for w in 0 1 2 4 6 8; do
        measure "${versions[2]}" bootstrap-benchmark.R "$w" 5 >"profile-$i-$w.csv"
    done
done
```

[Scaling run 1](scaling1.csv) · [Run 2](scaling2.csv) · [Run 3](scaling3.csv) ·
[Request profiles](profile.csv). The last file combines the 18 profile
runs, with `block` identifying the round.
