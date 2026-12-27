# Random numbers in threaded R

Set the seed once in the session. Each map position, future and
continuation gets its own stream at submission. In the following example,
changing the number of workers changes neither the bootstrap means nor
the session's next draw.

```r
bootstrap <- function(workers) {
    old <- options(threads = workers)
    on.exit(options(old))
    minutes <- faithful$waiting
    set.seed(42)
    means <- mtlapply(1:200, function(i) mean(sample(minutes, replace = TRUE)))
    list(means = means, next.draw = runif(1))
}

stopifnot(identical(bootstrap(1L), bootstrap(8L)))
```

Each call of `FUN` gets a stream identified by **position in X**.
Two copies of the same input get different streams. The worker number,
the order of claims and the number of draws made by previous
elements have no bearing on the result. A user can debug with one worker
and then turn the parallelism back up. Ordinary `lapply()` keeps its
single sequential stream and will generally give different numbers.

A nested `mtlapply()` on a worker runs its loop there. A nonempty inner
map reserves six draws from the enclosing invocation and uses a separate
stream for each inner position. The outer stream resumes after those
six draws, even when the caller catches an error from the inner map.

Random draws in `...` use the caller's generator if a supplied
argument is first evaluated while the map is active. For example, in
`mtlapply(1:2, function(i, y) c(y, runif(1L)), y = runif(1L))`, the
caller reserves six draws, then draws `y` once for both inputs. Each
call of `FUN` makes its other draw from that input's stream. Two
different arguments can be requested in either order. Evaluate them
in the caller before the map if the order matters.

A child can first request an argument through a shared closure. While
the map is active, the draw still belongs to the caller. For a map
started in the session, this also holds when a native callback first
reads the argument while the session is waiting inside another map.
See the [stream checks](../tests/native-thread/rng-streams.R) and the
[limits on exclusive access](native-threads.md#futures-inside-a-worker).

```r
set.seed(42)
a <- background(runif(3))
b <- background(runif(3))
c <- then(a, function(x) x + rnorm(3))
set.seed(99)
wait(b)
wait(c)
wait(a)
```

R assigns each stream when you submit `a`, `b` or `c`. Reseeding the
session affects future submissions. Waiting, including a second wait on
the same future, consumes no randomness. The continuation gets a fresh
stream even when its predecessor fails and the continuation never runs.

When a worker calls `background()` or `then()`, each submission reserves
six draws from that worker's current stream in automatic mode. The
child uses its own stream whether it runs on another worker or in the
caller's slot during a wait. The [nested future tests](../tests/native-thread/nested-futures.R)
compare both the children's draws and the callers' next draws across
pool widths.

## Who owns the state?

* In the session, `set.seed()` works as usual. Resetting it and replaying
  the same sequence of calls reproduces the same streams.
* In an element, future or continuation, `set.seed()` resets only that
  computation's generator. Its R calls and eligible native routines
  advance the same private state. Nothing is copied back on success,
  error, interruption or cancellation. In automatic mode, a bare
  `set.seed(i)` uses the submitting generator even after automatic draws.
  An explicit choice of kind persists within the invocation.
* Calling `set.seed(1)` in every element deliberately reproduces the same
  sequence. This is useful when comparing two methods on the same simulated
  data. For an independent simulation, set the seed once in the session.
  Distinct streams can still produce equal values, especially with `sample()`.
* If a replicate needs to survive reordering, subsetting or retrying in a
  separate call, supply a stable seed with that replicate. Positions alone
  cannot identify a data set across two different calls.

An exact match to an existing serial simulation is a different requirement.
If the first iteration draws until convergence, the starting point of
the second is unknown until the first finishes. For a bootstrap, one can
draw the resampling indices serially, then parallelize the expensive fits.
Use explicit mode below to preserve the caller's next draw too. If the
fit itself draws a variable number of times, retain the serial loop for
an exact replay.

### Explicit access to the global seed

The binding `.Random.seed` in `.GlobalEnv` still names the session's
actual state. A package may read it, install a saved state, draw, save
the new state and restore the original. Once a computation explicitly
reads or writes that binding, subsequent RNG calls within the invocation
use the session generator. A read alone can proceed concurrently. A draw
or reseed after it requires exclusive access and can change the session's
next draw. This exception is important for packages that manage their
own seeds. A local variable of the same name has no such effect.

For ordinary draws, locking each call would let scheduling decide who
gets which values. Holding a lock from `set.seed()` to the last draw
could serialize the entire simulation. Per-position state avoids both.

## The cost of the default

By default the caller advances by **six uniform draws** per submission.
A nonempty map counts once regardless of length or width. Each future and
each continuation counts once. An empty map consumes no draws. Cancellation
does not roll back a reservation.

This means that even `mtlapply(x, identity)` with nonempty `x` can create
or advance `.Random.seed`. A call that seeds itself also pays this cost.
In exchange, the caller can draw immediately after `background()` and
get the same result whether the worker has started or not. Reserving on
the first draw would make that outcome depend on timing. A separate
invisible submission counter would also have to survive saving and
restoring `.Random.seed`.

The caller reads the option at submission.

| `options(threads.rng = ...)` | Caller reservation | First ordinary draw in an element or future |
| --- | --- | --- |
| `"auto"` (default) | Six uniforms | Uses the assigned stream |
| `"explicit"` | None | Errors unless that computation called `set.seed()` |

Explicit mode catches accidental draws. In this mode the initial generator
is Mersenne-Twister. Set a seed before entering an unreviewed native
routine on a worker, since that code may draw through the C API. The
argument names `seed` and `rng` are available for `FUN` through `...`.

For example, a caller with an existing list of replicate seeds could
scope the setting to one function. The option applies to other submissions
in that session while the function runs.

```r
replay <- function(seeds, x) {
    old <- options(threads.rng = "explicit")
    on.exit(options(old))
    force(x)
    mtlapply(seeds, function(s) {
        set.seed(s, "Mersenne-Twister")
        mean(sample(x, replace = TRUE))
    })
}
```

Even in a one-worker map, the caller evaluates a supplied argument
when an input first needs it. If you pass `x = runif(1)`, all calls
that use `x` share one draw. An unused argument consumes no draws.
A closure that first uses `x` after the map returns forces
an ordinary promise. Put the draw inside `FUN` for separate values.
Results can still depend on scheduling if the code reads changing
bindings or submits new work in completion order.

## What other implementations do

| Approach | What it buys us |
| --- | --- |
| [R parallel](https://stat.ethz.ch/R-manual/R-devel/library/parallel/html/RngStream.html) gives streams to cluster members or forked processes. | Separates workers. [Load balancing](https://stat.ethz.ch/R-manual/R-devel/library/parallel/html/clusterApply.html) can change which worker runs a given input. [mirai](https://mirai.r-lib.org/reference/daemons.html) explicitly distinguishes a stream per daemon from a stream per submitted computation. |
| [future.apply](https://future.apply.futureverse.org/reference/future_lapply.html) with `future.seed = TRUE` assigns seeds per input and advances the caller predictably. Its default expects no draws. | A useful model for the behavior across worker counts and for detecting accidental RNG use. A list of seeds also supports replay by input. |
| [BiocParallel](https://bioconductor.org/packages/release/bioc/vignettes/BiocParallel/inst/doc/Random_Numbers.html) assigns a substream per element and controls the stream with `RNGseed` on the backend. | Reproducibility across serial and parallel backends without advancing the session RNG. Users manage a second seed and backend lifetime. |
| [Julia](https://docs.julialang.org/en/v1/stdlib/Random/#Random.TaskLocalRNG) associates randomness with tasks. Since 1.10, creating a task leaves the parent's draw sequence alone. | A natural fit for futures. The logical task graph has to stay stable as worker count changes. |
| [NumPy](https://numpy.org/doc/stable/reference/random/parallel.html) spawns child generators from a seed sequence. [JAX](https://docs.jax.dev/en/latest/random-numbers.html) passes and splits explicit keys. | Useful for building a hierarchy or replaying one branch. Requiring a key throughout existing R functions and C routines would make adoption difficult. |

## Two experiments that influence the design

An early prototype reused a stream across a worker's map inputs.
Seeding only the first position allowed different numbers of later
inputs to draw as the width changed. Each input now starts a new stream,
including when `mtlapply()` runs in the calling session.

I also compared twelve simulations drawing different numbers of uniforms
at two and four workers on Linux with R 4.6.2. With an L'Ecuyer-CMRG
parent, `mclapply(mc.set.seed = FALSE)` repeated initial draws within a
map. With `mc.set.seed = TRUE` the initial draws were distinct, but the
results changed with width. With `future_lapply(future.seed = TRUE)` both
the results and the caller's final state matched across widths.

**Check consecutive submissions as well.** In a separate experiment with
future.apply 1.21.0 and future 1.83.0, these two calls overlapped for all
twelve elements on the sequential backend and with two and four processes.

```r
library(future.apply)
set.seed(71, "L'Ecuyer-CMRG")
draw <- function(i) runif(1000)
a <- future_lapply(1:12, draw, future.seed = TRUE)
b <- future_lapply(1:12, draw, future.seed = TRUE)
sum(mapply(function(x, y) identical(x[3:1000], y[1:998]), a, b))
# 12 on the versions above. With a Mersenne-Twister parent I got 0.
```

The underlying pitfall is general. Advancing a CMRG state by two draws
and then jumping a stream lands two draws past the same jump from the
original state. Even a huge jump leaves almost the entire sequence in
common. Checking only the first value of each job would miss this.

## How it works

The [session RNG](../src/main/RNG.c) supports Mersenne-Twister and
L'Ecuyer-CMRG as parents in automatic mode. It converts the six uniforms
to a new CMRG root. Each word is `1 + floor(u * (m - 1))`, using the
first CMRG modulus for the first three words and the second modulus for
the remaining three. This avoids zero triples. It also avoids using the
same jump boundaries for successive submissions by a CMRG parent.

Position one uses the first stream jump from that root, position two
the second, and so on. The implementation uses the same [jump
arithmetic](../src/library/parallel/src/rngstream.h) as
`parallel::nextRNGStream()`. It computes the state from the index on
first use. Elements that never draw need no initialized generator.
The spacing between starting states within a map is 2^127 draws.
Separate submissions have separate roots without a corresponding
mathematical guarantee of separation.

Inside a task the automatic stream starts with L'Ecuyer-CMRG, Inversion
and Rejection. A local `set.seed(i)` can reset to the caller's uniform
generator. In a private stream, `set.seed(NULL)` and unsupported kinds
raise an error. R's public `GetRNGstate()`, draw functions and
`PutRNGstate()` use the calling interpreter. The private state includes
cached normal deviates and distribution parameters.

## Checks

The [runtime test](../tests/native-thread/rng-streams.R) compares the
streams with `parallel::nextRNGStream()` at different widths using both
parent kinds. It mixes R and native draws, reverses waits, checks
cancellation, exercises code that swaps the global seed and verifies
that a failed one-worker map keeps the caller's spare Box-Muller draw.

I tested the scheduling rule with a [standalone R model](../tests/native-thread/evidence/rng-streams.R)
that assigns these states to ordinary forked processes. All 200
bootstrap means and the next five session draws matched with one, two,
four and eight processes, including reversed input order and dynamic
scheduling. I tried both parent kinds and varied the number of draws by
element. This tests the policy on stock R, independently of the threaded
implementation.

The script also compares sequences of 1,000 uniforms after eight successive
maps of twelve elements each. It includes draws from the parent and, for
CMRG, repeats the experiment with a second parent one stream away. The
control recovered a 998-draw overlap. With the six-draw reservation I found
no run of eight identical draws at any offset in 4,656 pairs for
Mersenne-Twister and 18,721 pairs for CMRG.

To reproduce on Unix with stock R, run this from the source directory.

```sh
Rscript --vanilla tests/native-thread/evidence/rng-streams.R
```

A deterministic R model can check the scheduling contract. Statistical
quality across independently reserved roots still needs evaluation with
established test batteries.
