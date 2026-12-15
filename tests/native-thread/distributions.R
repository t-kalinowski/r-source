options(threads = 3L, warn = 2)

# Exercise the vectorized Rmath entry points at each supported arity.
prob <- rep(c(.05, .4, .95), 100L)
size <- rep(6, length(prob))
density <- function(x, size) {
    list(stats::dexp(x), stats::pchisq(x, 5), stats::qgeom(x, .25),
         stats::dt(x, 10), stats::ppois(x, 2), stats::qt(x, 5, ncp = .1),
         stats::dbeta(x, 2, 3), stats::pbinom(2, size, x),
         stats::qcauchy(x), stats::df(x, 3, 4), stats::pgamma(x, 2),
         stats::qlnorm(x), stats::dlogis(x), stats::pnbinom(2, size, x),
         stats::qnbinom(x, size, mu = 1), stats::dweibull(x, 4),
         stats::punif(x), stats::qchisq(x, 3, ncp = .01),
         stats::dhyper(2, size, 3, 4), stats::pbeta(x, 2, 3, ncp = 1),
         stats::qf(x, 4, 5, ncp = 2))
}
expected <- density(prob, size)
for (fn in list(density, compiler::cmpfun(density))) {
    job <- background(fn(prob, size))
    stopifnot(identical(wait(job), expected),
              thread_info(job)[["worker_copy_bytes"]] == 0)
}

draw <- function(i, p) {
    set.seed(i)
    n <- length(p)
    list(stats::rbeta(n, 2, 3), stats::rchisq(n, 5), stats::rchisq(n, 2, ncp = 1),
         stats::rgeom(n, p), stats::rf(n, 4, 7), stats::rcauchy(n),
         stats::rlnorm(n), stats::rlogis(n), stats::rnbinom(n, 4, p),
         stats::rnbinom(n, 4, mu = p), stats::rweibull(n, p),
         stats::rhyper(n, 2, 5, 3), stats::rmultinom(3L, 20L, c(.2, .8)))
}
expected <- lapply(1:12, draw, p = prob)
state <- .Random.seed
stopifnot(identical(mtlapply(1:12, draw, p = prob), expected),
          identical(.Random.seed, state))
job <- background(draw(1L, prob))
stopifnot(identical(wait(job), expected[[1L]]),
          thread_info(job)[["worker_copy_bytes"]] == 0)
unseeded <- tryCatch(wait(background(stats::rbeta(3L, 1, 1))), error = identity)
stopifnot(inherits(unseeded, "thread_error"),
          grepl("set.seed", conditionMessage(unseeded), fixed = TRUE))
cat("Vectorized distributions, shared parameter vectors and seeded draws passed\n")
