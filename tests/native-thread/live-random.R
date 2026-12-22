options(threads.rng = "explicit", threads = 4L, warn = 2)

# Two calls to the registered stats routine per input. The worker
# should be able to check its registration while the caller waits.
points <- function(i) {
    set.seed(i)
    x <- runif(100L)
    y <- runif(100L)
    4 * mean(x*x + y*y <= 1)
}
expected <- lapply(1:60, points)
stopifnot(identical(mtlapply(1:60, points), expected))
before <- thread_info()$session_requests
again <- mtlapply(1:60, points)
stopifnot(identical(again, expected), thread_info()$session_requests == before)

weights <- (1:500) / 500
draw <- function(i, kind) {
    set.seed(i, kind)
    list(RNGkind(), sample(letters), sample.int(500L, 1200L, TRUE, weights),
         sample.int(10L, 8L, prob = weights[1:10]),
         sample.int(2e7, 20L), sample.int(2^36, 10L))
}
for (kind in c("Mersenne-Twister", "L'Ecuyer-CMRG")) {
    expected <- lapply(1:12, draw, kind = kind)
    set.seed(417L, "Mersenne-Twister")
    before <- .Random.seed
    stopifnot(identical(mtlapply(1:12, draw, kind = kind), expected),
              identical(before, .Random.seed), identical(weights, (1:500) / 500))

    jobs <- lapply(1:12, function(i) background(draw, i, kind))
    session <- sample.int(1000000L, 4000L)
    for (i in seq_along(jobs))
        stopifnot(identical(wait(jobs[[i]]), expected[[i]]))
    set.seed(417L)
    stopifnot(identical(session, sample.int(1000000L, 4000L)))
}

# A reused OS thread cannot retain a prior job's stream or generator.
options(threads = 1L)
before <- .Random.seed
first <- background({ set.seed(8L, "L'Ecuyer-CMRG"); sample.int(10L) })
invisible(wait(first))
stopifnot(identical(wait(background(RNGkind())), RNGkind()))
unseeded <- function(job) {
    err <- tryCatch(wait(job), error = identity)
    stopifnot(inherits(err, "thread_error"),
              grepl("set.seed", conditionMessage(err), fixed = TRUE))
}
unseeded(then(first, function(x) sample(x)))
unseeded(background(set.seed(NULL)))
unseeded(background(set.seed(10L, "user-supplied")))
unseeded(background(RNGkind("user-supplied")))
# An explicit lookup sees the ordinary global binding. set.seed() and
# draws in a worker use that invocation's stream without changing it.
stopifnot(identical(wait(background(.Random.seed)), before),
          identical(wait(background({
              set.seed(2L)
              runif(12L)
              get(".Random.seed", globalenv())
          })), before))
local_seed <- local({ .Random.seed <- 91L; function() .Random.seed })
stopifnot(identical(wait(background(local_seed)), 91L))
failed <- background({ set.seed(2L); stop("discard") })
stopifnot(inherits(tryCatch(wait(failed), error = identity), "thread_error"))
unseeded(background(sample.int(10L)))
stopifnot(identical(before, .Random.seed))

# Holding a reference to the old state must not see the caller overwrite
# it in place. The next lookup must see the newly published state.
gate <- new.env()
set.seed(11L)
expected_seed <- .Random.seed
set.seed(11L)
reader <- background({
    old <- .Random.seed
    gate$ready <- TRUE
    while (is.null(gate$done)) {}
    list(old, .Random.seed)
})
while (is.null(gate$ready) && !resolved(reader)) thread_poll()
stopifnot(isTRUE(gate$ready))
invisible(runif(5L))
gate$done <- TRUE
stopifnot(identical(wait(reader), list(expected_seed, .Random.seed)))
invisible(wait(background(assign(".Random.seed", before, globalenv()))))
stopifnot(identical(.Random.seed, before))

# The loaded stats DLL must use the same stream as base sampling. Change
# the session's normal generator and leave a Box-Muller value cached.
options(threads = 4L)
continuous <- function(i) {
    set.seed(i, if (i %% 2L) "Mersenne-Twister" else "L'Ecuyer-CMRG")
    list(runif(1:7, i:10, 25), rnorm(12L, c(-1, 1)), sample.int(123L, 4L),
         rexp(15L), rcauchy(20L), rlogis(17L), rlnorm(13L), rweibull(5L, 1.1),
         rnorm(65536L))
}
expected <- lapply(1:8, continuous)
set.seed(917L, "Mersenne-Twister", "Box-Muller")
invisible(rnorm(1L))
next_draws <- rnorm(30L)
set.seed(917L, "Mersenne-Twister", "Box-Muller")
invisible(rnorm(1L))
before <- .Random.seed
jobs <- lapply(1:8, function(i) background(continuous, i))
invisible(gc())
for (i in seq_along(jobs))
    stopifnot(identical(wait(jobs[[i]]), expected[[i]]),
              thread_info(jobs[[i]])[["native_calls"]] == 8)
stopifnot(identical(before, .Random.seed), identical(rnorm(30L), next_draws))
no_seed <- background(rnorm(10L))
unseeded(no_seed)
stopifnot(thread_info(no_seed)[["native_calls"]] == 1)
set.seed(917L, normal.kind = "Inversion")
stopifnot(identical(mtlapply(1:8, continuous), expected))

# Vary parameters both between and within calls. Mathlib caches setup
# values for a fixed shape, even across unrelated R calls.
discrete <- function(i) {
    set.seed(i)
    p <- i/10
    n <- 400L
    list(rpois(n, c(i, 20 * i)), rbinom(n, c(12L, 1000L), p),
         rgamma(n, c(i / 10, i + 2)), rbeta(n, i, c(p, 3)),
         rchisq(n, i), rchisq(n, i, 10), rt(n, i), rf(n, 2, i),
         rgeom(n, p), rnbinom(n, 7, p), rnbinom(n, 2, mu = i),
         rhyper(n, 200L, i * 50L, c(3L, 60L)))
}
expected <- lapply(1:8, discrete)
jobs <- lapply(1:8, function(i) background(discrete, i))
for (i in rev(seq_along(jobs))) {
    reference <- discrete(i)
    stopifnot(identical(reference, expected[[i]]),
              identical(wait(jobs[[i]]), reference))
}
stopifnot(identical(mtlapply(1:8, discrete), expected))

# The stats entry point promotes an integer output through REPROTECT
# when a draw exceeds INT_MAX. A protected input must survive the GC.
overflow <- function() {
    set.seed(987L)
    rpois(4L, c(1, 2^33))
}
stopifnot(identical(wait(background(overflow)), overflow()))

# Probability normalization must leave shared inputs and their names intact.
prob <- c(low = 3, medium = 2, high = 1)
multinomial <- function(i) {
    set.seed(i)
    list(rmultinom(5L, 10L, prob), rmultinom(3L, 10L, 1:3))
}
stopifnot(identical(mtlapply(1:8, multinomial), lapply(1:8, multinomial)),
          identical(prob, c(low = 3, medium = 2, high = 1)))
