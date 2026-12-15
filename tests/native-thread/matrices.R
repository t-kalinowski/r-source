options(threads = 3L, warn = 2)
x <- matrix(rep(1:9 + .5, 1000L), ncol = 9L)
colnames(x) <- letters[1:9]
# Retain the input as well as the product. A writable pointer request
# would materialize the input in the worker and release the main pin.
f <- background(list(crossprod(x), x))
v <- wait(f)
thread_poll()
stopifnot(identical(v, list(crossprod(x), x)),
          thread_info()$pinned_bytes == 8 * length(x))
x[1, 1] <- -100
stopifnot(identical(v[[1]], crossprod(v[[2]])), v[[2]][1, 1] == 1.5)

# Reading an attribute wrapper in the caller can lock its data. It must
# continue to support pointer reads and ordinary copy-on-modify.
locked <- matrix(rep(3.5, 9000L), ncol = 9L)
colnames(locked) <- letters[1:9]
expected <- crossprod(locked)
later <- background(list(crossprod(locked), locked))
stopifnot(thread_info(later)[["input_shared_bytes"]] == 8 * length(locked),
          identical(crossprod(locked), expected))
locked[1, 1] <- -2
stopifnot(identical(wait(later)[[1]], expected), wait(later)[[2]][1, 1] == 3.5)

# Row and column summaries should also leave a shared input as a view.
m <- matrix(rep(2, 10000L), ncol = 10L)
before <- thread_info()$pinned_bytes
summaries <- background(list(rowSums(m), colMeans(m), m))
stopifnot(identical(wait(summaries), list(rowSums(m), colMeans(m), m)))
thread_poll()
stopifnot(thread_info()$pinned_bytes == before + 8 * length(m))

products <- function(m) {
    other <- m + 1
    list(m %*% t(other), crossprod(m), crossprod(m, other),
         tcrossprod(m), tcrossprod(m, other), rowSums(m), colMeans(m))
}
a <- x[1:12, ]
b <- a
b[3, 4] <- NA_real_
cases <- rep(list(a, b, a + 3i, a[0, ], a[, 0], matrix(1:30, 6)), 4L)
stopifnot(identical(mtlapply(cases, products), lapply(cases, products)))
stopifnot(identical(wait(background((1:3) %*% (1:3))), (1:3) %*% (1:3)))
for (values in list(rep(c(TRUE, FALSE, NA), 16L), rep.int(1:4, 12L),
                    rep(c(.5, NA_real_), 24L), rep(1 + 3i, 48L),
                    as.raw(1:48), rep(letters[1:4], 12L))) {
    mat <- matrix(values, 6L, dimnames = list(letters[1:6], LETTERS[1:8]))
    cube <- array(values, c(2L, 4L, 6L))
    job <- background(list(t(mat), aperm(cube, c(2L, 3L, 1L))))
    stopifnot(identical(wait(job), list(t(mat), aperm(cube, c(2L, 3L, 1L)))),
              thread_info(job)[["worker_copy_bytes"]] == 0)
}
err <- tryCatch(wait(background(x %*% x)), error = conditionMessage)
stopifnot(grepl("non-conformable arguments", err, fixed = TRUE))
cat("Read-only matrix products, complex inputs and dimnames passed\n")
