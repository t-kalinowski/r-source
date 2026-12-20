# Random numbers in threaded R

**Proposal.** Set the seed once in the session. Give each map element,
future or continuation its own stream. A call to `set.seed()` inside that
computation affects only its own draws. Reserve the streams at submission
so the choice of stream is independent of worker count and execution order.

The [current implementation](native-threads.md#captured-and-private-state)
still requires an explicit seed in a worker. The next examples describe
the proposal.

## What a user would write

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

Give each call of `FUN` its own stream, identified by **position in X**.
Two copies of the same input get different streams. The worker number,
batch boundaries, work stealing and the number of draws made by previous
elements have no bearing on the result. A user can debug with one worker
and then turn the parallelism back up. Ordinary `lapply()` keeps its
single sequential stream and will generally give different numbers.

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

Assign a stream when each of `a`, `b` and `c` is submitted. Reseeding the
session affects future submissions. Waiting, including a second wait on
the same future, consumes no randomness. The continuation gets a fresh
stream even when its predecessor fails and the continuation never runs.

## Who owns the state?

* In the session, `set.seed()` works as usual. Resetting it and replaying
  the same sequence of calls reproduces the same streams.
* In an element, future or continuation, `set.seed()` resets only that
  computation's generator. Its R calls and eligible native routines
  advance the same private state. Nothing is copied back on success,
  error, interruption or cancellation.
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

A lock around `set.seed()` would protect the update, but a different worker
could draw the very next value. Locking every draw would let the scheduler
decide who gets which values. Holding the lock from seed to last draw could
serialize the entire simulation. This is a question of who owns a sequence
of draws. It requires no change to ordinary shared binding lookup or to
process-wide effects such as changing the working directory.

## The cost of the default

Reserve **one fixed block of session randomness per accepted submission**
in submission order. A nonempty map counts once, regardless of length or
width. Each future and each continuation counts once. Empty maps and calls
rejected before acceptance reserve nothing. Never roll back a reservation.
A cancelled job might have a later sibling already running.

This means that even `mtlapply(x, identity)` with nonempty `x` can create
or advance `.Random.seed`. A call that seeds itself also pays this cost.
In exchange, the caller can draw immediately after `background()` and
get the same result whether the worker has started or not. Reserving on
the first draw would make that outcome depend on timing. A separate
invisible submission counter would also have to survive saving and
restoring `.Random.seed`.

I would expose **one option**. Capture it at submission, as we do for
other scheduling choices.

| `options(threads.rng = ...)` | Session reservation | First draw in an element or future |
| --- | --- | --- |
| `"auto"` (default) | One block | Uses its assigned stream |
| `"explicit"` | None | Errors unless that computation called `set.seed()` |

The explicit setting lets a caller preserve the session stream and catch
an unexpected draw in a supposedly deterministic calculation. In that
mode the initial kind remains Mersenne-Twister, as in today's workers.
Keep `seed` and `rng` available to functions receiving `...`. There is no
need for a new argument on each entry point, a global-lock mode, a pool
seed, or a separate API for drawing random numbers.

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

These rules cover draws made **by the computation**. An argument evaluated
in the session still uses the session RNG. Put the draw in `FUN` if it
should happen once per element. For example, passing `x = runif(1)` in
`...` can force a single shared promise. A snapshot can instead have a
promise per batch. Precompute shared inputs in the session. Code that
depends on a race over shared data or submits new work in completion order
can still vary across runs.

## What other implementations do

| Approach | What it buys us |
| --- | --- |
| [R parallel](https://stat.ethz.ch/R-manual/R-devel/library/parallel/html/RngStream.html) gives streams to cluster members or forked processes. | Separates workers. [Load balancing](https://stat.ethz.ch/R-manual/R-devel/library/parallel/html/clusterApply.html) can change which worker runs a given input. [mirai](https://mirai.r-lib.org/reference/daemons.html) explicitly distinguishes a stream per daemon from a stream per submitted computation. |
| [future.apply](https://future.apply.futureverse.org/reference/future_lapply.html) with `future.seed = TRUE` assigns seeds per input and advances the caller predictably. Its default expects no draws. | A useful model for the behavior across worker counts and for detecting accidental RNG use. A list of seeds also supports replay by input. |
| [BiocParallel](https://bioconductor.org/packages/release/bioc/vignettes/BiocParallel/inst/doc/Random_Numbers.html) assigns a substream per element and controls the stream with `RNGseed` on the backend. | Reproducibility across serial and parallel backends without advancing the session RNG. Users manage a second seed and backend lifetime. |
| [Julia](https://docs.julialang.org/en/v1/stdlib/Random/#Random.TaskLocalRNG) associates randomness with tasks. Since 1.10, creating a task leaves the parent's draw sequence alone. | A natural fit for futures. The logical task graph has to stay stable as worker count changes. |
| [NumPy](https://numpy.org/doc/stable/reference/random/parallel.html) spawns child generators from a seed sequence. [JAX](https://docs.jax.dev/en/latest/random-numbers.html) passes and splits explicit keys. | Useful for building a hierarchy or replaying one branch. Requiring a key throughout existing R functions and C routines would make adoption difficult. |

## Two experiments that influence the design

Before the scheduler change a job could share a stream across map elements. With 32 inputs,
I called `set.seed()` only at position one and tried to sample at every
position. At two workers the first four calls could draw. At four workers
the first two could draw. At eight workers only the first could draw.
Both direct and snapshot evaluation showed this behavior. Workers now
discard the stream after each invocation of `FUN`. Running that experiment
now requires a seed at every position. The width-one path still uses the
session for all 32.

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

## How I would prototype it

1. Use R's existing [L'Ecuyer-CMRG streams](https://stat.ethz.ch/R-manual/R-devel/library/parallel/html/RngStream.html).
   They have a six-word state and a jump of 2^127 draws between streams.
   Do not switch the caller's RNG kind. Restrict the first prototype to
   the built-in Mersenne-Twister and L'Ecuyer-CMRG parents. For other
   generators, report the limitation at submission and offer explicit mode.
2. For the reservation, try six consecutive session uniforms once per
   call. Form a fresh CMRG root with word `1 + floor(u * (m - 1))`,
   using the generator's first modulus for the first three words and
   second modulus for the other three. This avoids invalid zero triples
   and a bottleneck of one randomly chosen 31-bit integer seed. Apply
   this rule to either parent kind to avoid reusing the parent's own
   jump boundaries. This conversion is a candidate for statistical review.
   The stream spacing within a map follows from the jump. Roots across
   submissions have no such mathematical separation guarantee.
3. Use the first stream jump from that root for position one, the second
   for position two, and so on. Jump from the saved start each time,
   independently of the actual number of draws. Factor the existing jump
   arithmetic out of [parallel](../src/library/parallel/src/rngstream.c)
   for reuse in base. Compute batch starts by jump powers and advance
   locally, or compute the state from the index on first use. Avoid a
   list of seeds for every input and skip generator initialization in
   elements that never draw.
4. Make each direct and snapshot call, including a continuation, enter and
   leave its own RNG context. Do the same around each width-one map element,
   with cleanup on nonlocal exit. The session's generator, cached normal
   variate and distribution caches must be protected. Keep ordinary
   `lapply()` and the installed C API unchanged. In supported native calls,
   `GetRNGstate()`, draws and `PutRNGstate()` use the active context.
5. In automatic mode `RNGkind()` in a task reports L'Ecuyer-CMRG with
   Inversion and Rejection. `set.seed(i)` uses the current local kind.
   To retain this prototype's seeded Mersenne-Twister values, use
   `set.seed(i, "Mersenne-Twister")` or explicit mode. Continue to reject
   worker `set.seed(NULL)`, direct access to the session's `.Random.seed`
   and unsupported generator settings. Nested submissions remain outside
   the current contract.

I tested the scheduling rule with a [standalone R model](../tests/native-thread/evidence/rng-streams.R)
that assigns the proposed states to ordinary forked processes. All 200
bootstrap means and the next five session draws matched with one, two,
four and eight processes, including reversed input order and dynamic
scheduling. I tried both parent kinds and varied the number of draws by
element. This tests the policy on stock R, independently of the threaded
implementation.

The script also compares sequences of 1,000 uniforms after eight successive
maps of twelve elements each. It includes draws from the parent and, for
CMRG, repeats the experiment with a second parent one stream away. The
control recovered a 998-draw overlap. With the proposed reservation I found
no run of eight identical draws at any offset in 4,656 pairs for
Mersenne-Twister and 18,721 pairs for CMRG.

To reproduce on Unix with stock R, run this from the source directory.

```sh
Rscript --vanilla tests/native-thread/evidence/rng-streams.R
```

Before adopting the conversion, check the resulting streams together and
across successive submissions with established statistical test batteries.
Exercise both parent kinds, including a parent already assigned a stream
by another parallel backend. A deterministic R model can confirm the
scheduling contract. It cannot establish statistical quality.

For the runtime tests, compare values and the caller's next several draws
across widths, backends, uneven work, reversed waits, reseeding while work
is pending, failure, cancellation and worker reuse. Check that a saved
session seed replays a submission, a local seed cannot leak to its neighbor,
and successive calls never reproduce the shifted overlap above. Include
mixed R and native draws, a caller with a spare Box-Muller variate, empty
inputs, unused arguments and the unchanged serial `lapply()` path.
