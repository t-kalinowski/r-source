options(threads = 3L, warn = 2)

# Load no separate copy of the stats DLL. Start with a cold export.
p <- structure(c(.1, .5, NA_real_, NaN, .8, .95), dim = c(2L, 3L),
               dimnames = list(NULL, letters[1:3]))
first <- background(stats::dnorm(p))
stopifnot(identical(wait(first), dnorm(p)), thread_info(first)[["native_calls"]] == 1)

probabilities <- function(x) {
    list(dnorm(x, mean = 1L, log = TRUE), pnorm(x), qnorm(x),
         dunif(x), punif(x), qunif(x), dexp(x), pexp(x), qexp(x),
         dcauchy(x), pcauchy(x), qcauchy(x), dlogis(x), plogis(x), qlogis(x),
         dlnorm(x), plnorm(x), qlnorm(x),
         dweibull(x, 3), pweibull(x, 3), qweibull(x, 3))
}
cases <- list(p, numeric(), c(FALSE, NA, TRUE), rep(.5, 2000L))
for (fn in list(probabilities, compiler::cmpfun(probabilities))) {
    jobs <- lapply(cases, function(x) background(fn, x))
    invisible(gc())
    for (i in seq_along(cases)) {
        stopifnot(identical(wait(jobs[[i]]), fn(cases[[i]])),
                  thread_info(jobs[[i]])[["native_calls"]] == 21)
    }
}
stopifnot(identical(wait(background(dnorm(1:5000))), dnorm(1:5000)),
          identical(wait(background(suppressWarnings(qnorm(-1)))), suppressWarnings(qnorm(-1))))
f <- factor("low")
bad <- tryCatch(wait(background(dnorm(f))), error = identity)
stopifnot(inherits(bad, "simpleError"), identical(conditionMessage(bad),
          tryCatch(dnorm(f), error = conditionMessage)))

# Other routines in the same DLL use the same registered signatures
# with exclusive access. They share the active computation's RNG.
sigma <- diag(2L)
fit <- function(i) {
    set.seed(i)
    list(stats::rWishart(1L, 5L, sigma), stats::fft(1:10), stats::nextn(101))
}
job <- background(fit, 595L)
stopifnot(identical(wait(job), fit(595L)), thread_info(job)[["exclusive"]] == 1,
          identical(mtlapply(1:4, fit), lapply(1:4, fit)))

# Both paths must still check arity before entering a DLL.
options(threads.rng = "explicit")
set.seed(52L)
seed <- .Random.seed
normal <- getDLLRegisteredRoutines("stats")$.Call$dnorm
stopifnot(inherits(normal, "NativeSymbolInfo"))
for (job in list(background(.Call(stats:::C_fft, 1:10)),
                 background(.Call(normal, 1L)))) {
    bad <- tryCatch(wait(job), error = identity)
    stopifnot(inherits(bad, "thread_error"), grepl(".Call", conditionMessage(bad), fixed = TRUE),
              thread_info(job)[["native_calls"]] == 0)
}
stopifnot(identical(seed, .Random.seed))

# Exercise all three arities of the density and probability wrappers.
tails <- function(p) {
    list(dpois(1:3, 4L), pgeom(1:3, p), qt(p, 5), dgamma(p, 2),
         qbinom(p, 100L, .2), pbeta(p, 2, 4), dhyper(2, 12, 5, 8),
         pf(p, 10, 3, ncp = 2), qtukey(p, 5, 30))
}
levels <- list(c(.1, .15, .25), c(.75, .8, .9))
stopifnot(identical(mtlapply(levels, tails), lapply(levels, tails)))

# Both complete and pairwise covariance allocate their scratch storage
# through the public R API. Retain the dimnames across session GC.
summarize <- function(x) {
    list(stats::sd(x, na.rm = TRUE), stats::var(x), stats::var(x, na.rm = TRUE),
         stats::cov(x, x + 1), stats::cor(x, x + 1),
         stats::cov(x, x, use = "pairwise"), stats::cor(x, x, use = "complete"))
}
x <- matrix(1:120, ncol = 4L, dimnames = list(NULL, letters[1:4]))
missing <- x
missing[2, 3] <- NA_integer_
inputs <- list(x, missing, 1:100, c(1, 2, NA, 4), as.double(x))
for (fn in list(summarize, compiler::cmpfun(summarize))) {
    jobs <- lapply(inputs, function(x) background(fn, x))
    invisible(gc())
    for (i in seq_along(inputs)) {
        stopifnot(identical(wait(jobs[[i]]), fn(inputs[[i]])),
                  thread_info(jobs[[i]])[["native_calls"]] == 7)
    }
}
stopifnot(identical(wait(background(cov(x))), cov(x)),
          identical(wait(background(cor(missing))), cor(missing)),
          identical(mtlapply(inputs, sd, na.rm = TRUE), lapply(inputs, sd, na.rm = TRUE)))
warn <- function() tryCatch(cor(1:4, c(1, 1, 1, 1)), warning = conditionMessage)
stopifnot(identical(wait(background(warn)), warn()))
problem <- tryCatch(wait(background(cov(1:4, 1:3))), error = identity)
stopifnot(inherits(problem, "simpleError"),
          identical(conditionMessage(problem), tryCatch(cov(1:4, 1:3), error = conditionMessage)))
cat("Shared stats distributions, covariance and native dispatch passed\n")
