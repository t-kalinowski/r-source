options(threads = 4L, warn = 2)
offset <- c(x = 2, y = -1)
loss <- function(p, target) sum((p - target)^2)
gradient <- function(p, target) 2 * (p - target)
solve_one <- function(i) {
    target <- offset * i
    start <- c(x = -3, y = 2)
    fit <- stats::optim(start, loss, gradient, target = target,
                        method = "BFGS", hessian = TRUE)
    bounded <- stats::optim(start, loss, target = target, method = "L-BFGS-B",
                            lower = -4, upper = 4)
    list(fit, bounded, stats::optimHess(fit$par, loss, gradient, target = target),
         stats::optimize(function(x) (x - i)^2, c(-20, 20)),
         stats::uniroot(function(x) x^2 - i, c(0, 10)),
         stats::integrate(function(x) x^i, 0, 1),
         stats::integrate(stats::dnorm, -Inf, Inf))
}
expected <- lapply(1:12, solve_one)
for (fun in list(solve_one, compiler::cmpfun(solve_one))) {
    stopifnot(identical(mtlapply(1:12, fun), expected))
}

# Nested evaluation must preserve local state and the captured input
# through collections and through an error signalled by a callback.
data <- rep(3, 100000L)
fit <- background({
    n <- 0L
    fn <- function(p) {
        n <<- n + 1L
        if (n == 2L) gc()
        sum((data - p)^2)
    }
    list(stats::optimize(fn, c(1, 5)), n)
})
data[1L] <- 10
answer <- wait(fit)
stopifnot(abs(answer[[1L]]$minimum - 3) < 1e-5, answer[[2L]] > 2L,
          thread_info(fit)[["worker_copy_bytes"]] == 0)
bad <- background(stats::integrate(function(x) stop("integrand"), 0, 1))
problem <- tryCatch(wait(bad), error = identity)
stopifnot(inherits(problem, "thread_error"), conditionMessage(problem) == "integrand")

# A callback cannot change captured state or use a forbidden primitive.
for (fn in list(function(x) { offset <<- x; x },
                function(x) { options(digits = 1L); x })) {
    problem <- tryCatch(wait(background(stats::optimize(fn, 1:2))), error = identity)
    stopifnot(inherits(problem, "thread_error"))
}
stopifnot(identical(offset, c(x = 2, y = -1)))
stochastic <- function() stats::optim(c(1, 2), sum, method = "SANN",
                                     control = list(maxit = 5L))
problem <- tryCatch(wait(background(stochastic())), error = identity)
stopifnot(inherits(problem, "thread_error"), grepl("set.seed", conditionMessage(problem)))
set.seed(81L)
stopifnot(identical(wait(background({ set.seed(81L); stochastic() })), stochastic()))
cat("Native optimization, root finding and integration with R callbacks passed\n")
