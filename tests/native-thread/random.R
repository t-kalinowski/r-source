options(threads = 3L, warn = 2)
draw <- function(i, kind = "Mersenne-Twister") {
    set.seed(i, kind = kind)
    list(RNGkind(), stats::runif(20), stats::rnorm(50), stats::rpois(15, 3),
         stats::rbinom(30, 10, .2), stats::rexp(40), stats::rgamma(4, 7),
         stats::rt(20, 8), sample(letters, 10), sample.int(20000000L, 10L))
}
for (kind in c("Mersenne-Twister", "L'Ecuyer-CMRG")) {
    expected <- lapply(1:30, draw, kind = kind)
    set.seed(4242, kind = "Mersenne-Twister")
    state <- .Random.seed
    for (n in c(2L, 3L)) {
        options(threads = n)
        stopifnot(identical(mtlapply(1:30, draw, kind = kind), expected),
                  identical(.Random.seed, state))
    }
}
options(threads = 1L)
# A single permanent thread runs all these jobs. Neither its generator
# kind nor the previous stream may survive an error, success or cancellation.
expect_failure <- function(f) {
    err <- tryCatch(wait(f), error = identity)
    stopifnot(inherits(err, "thread_error"), grepl("set.seed", conditionMessage(err), fixed = TRUE))
}
first <- background({ set.seed(7L, kind = "L'Ecuyer-CMRG"); stats::rnorm(5L) })
invisible(wait(first))
expect_failure(then(first, function(x) stats::runif(1L)))
err <- try(wait(background({ set.seed(3L); stop("failed") })), silent = TRUE)
stopifnot(inherits(err, "try-error"))
expect_failure(background(sample(10L)))
expect_failure(background(set.seed(NULL)))
expect_failure(background(set.seed(42L, "user-supplied")))
expect_failure(background(RNGkind("user-supplied")))
blocked <- tryCatch(background(.Random.seed), error = conditionMessage)
stopifnot(grepl("set.seed", blocked, fixed = TRUE))
busy <- background({ set.seed(5L); repeat {} })
while (thread_status(busy) == "queued") {}
stopifnot(cancel(busy), inherits(try(wait(busy), silent = TRUE), "try-error"))
expect_failure(background(rnorm(2L)))
stopifnot(identical(.Random.seed, state))
set.seed(7L)
expected <- list(RNGkind(), rnorm(10), runif(1))
state <- .Random.seed
again <- background({ set.seed(7L); list(RNGkind(), rnorm(10), runif(1)) })
stopifnot(identical(wait(again), expected), identical(.Random.seed, state))
cat("Explicit per-job RNG streams and caller isolation passed\n")
