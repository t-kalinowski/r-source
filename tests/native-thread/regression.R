options(threads = 3L, warn = 2)
z <- seq(-1, 1, length.out = 200L)
x <- cbind(constant = 1, z, square = z^2)
y <- 1 + 2 * z + sin(z)
a <- x + 0
b <- y + 0
fit <- function(i) stats::lm.fit(x, y + i)
expected <- lapply(1:12, fit)
for (fun in list(fit, compiler::cmpfun(fit))) {
    result <- mtlapply(1:12, fun)
    stopifnot(identical(result, expected))
}

# Check rank deficiency, several responses, and the weighted solver.
w <- rep(c(.75, 1, 1.25, 1), 50L)
multi <- cbind(y, cos(z))
deficient <- cbind(x, another = z)
job <- background(list(stats::lm.fit(deficient, multi),
                       stats::lm.wfit(x, y, w)))
stopifnot(identical(wait(job), list(stats::lm.fit(deficient, multi),
                                    stats::lm.wfit(x, y, w))))
# The Fortran solver overwrites its local QR, residual and effects work
# vectors. Reading the design must not require an additional writable copy.
job <- background(list(stats::lm.fit(x, y), x, y))
result <- wait(job)
thread_poll()
stopifnot(thread_info()$pinned_bytes == 8 * (length(x) + length(y)))
stopifnot(identical(result, list(stats::lm.fit(a, b), a, b)),
          identical(x, a), identical(y, b),
          thread_info(job)[["result_shared_bytes"]] >= 8 * (2 * length(x) + length(y)))
bad <- tryCatch(wait(background(stats::lm.fit(deficient, y, singular.ok = FALSE))),
                error = identity)
stopifnot(inherits(bad, "thread_error"),
          grepl("singular fit", conditionMessage(bad), fixed = TRUE),
          identical(wait(background(fit(1L))), expected[[1L]]))
cat("Concurrent QR fits, multiple responses, weights and input isolation passed\n")
