options(threads = 3L, threads.direct = TRUE, warn = 2)
products <- function(m) {
    other <- m + 1
    list(m %*% t(other), crossprod(m), crossprod(m, other),
         tcrossprod(m), tcrossprod(m, other), rowSums(m), colMeans(m),
         rowMeans(m, na.rm = TRUE), colSums(m, na.rm = TRUE))
}
x <- matrix((1:24) + .5, 6L, dimnames = list(letters[1:6], LETTERS[1:4]))
bad <- x
bad[3, 4] <- NA_real_
cases <- rep(list(x, bad, x + 3i, x[0, ], x[, 0], matrix(1:30, 6)), 2L)
for (mode in c("default", "internal", "blas")) {
    options(matprod = mode)
    stopifnot(identical(mtlapply(cases, products), lapply(cases, products)))
}
options(matprod = "default")

# Create arrays and transpose all storage types in worker frames.
reshape <- function(values) {
    mat <- matrix(values, 6L, byrow = TRUE,
                  dimnames = list(letters[1:6], LETTERS[1:8]))
    cube <- array(values, c(2L, 4L, 6L))
    list(mat, t(mat), aperm(cube, c(2L, 3L, 1L)),
         row(mat), col(mat), drop(mat[, 1, drop = FALSE]))
}
vectors <- list(rep(c(TRUE, FALSE, NA), 16L), 1:48, rep(c(.5, NA_real_), 24L),
                rep(1 + 3i, 48L), as.raw(1:48), rep(letters[1:4], 12L))
stopifnot(identical(mtlapply(vectors, reshape), lapply(vectors, reshape)))
bind <- function(x) {
    m <- matrix(x, ncol = 4L)
    list(cbind(x, y = x, deparse.level = 2L),
         rbind(x, x[1:2]), cbind(m, x[1:12]), rbind(m, x[1:4]))
}
cols <- c(vectors, list(as.character(1:48), as.list(1:48)))
for (f in list(bind, compiler::cmpfun(bind)))
    stopifnot(identical(mtlapply(cols, f), lapply(cols, bind)))
df <- data.frame(i = 1:5, x = letters[1:5])
combine <- function(d) list(cbind(d, y = 1:5), rbind(d, d))
stopifnot(identical(wait(background(combine, df)), combine(df)))
recycle <- function() {
    gctorture(TRUE)
    on.exit(gctorture(FALSE))
    list(cbind(1:4, c(TRUE, NA), 5:8 / 2), rbind(1:4, "x"), cbind(1:4, 1i))
}
stopifnot(identical(wait(background(recycle)), recycle()))
problem <- tryCatch(wait(background(x %*% x)), error = identity)
stopifnot(inherits(problem, "thread_error"),
          grepl("non-conformable arguments", conditionMessage(problem), fixed = TRUE))

checks <- function(x) list(diag(x, 4L, 4L), is.nan(x), is.infinite(x))
inputs <- list(1:4, as.double(1:4), c(1, Inf, NA, NaN), c(1, NaN, Inf, 2 + 3i),
               c(TRUE, NA, FALSE, TRUE), as.raw(1:4))
stopifnot(identical(mtlapply(inputs, checks), lapply(inputs, checks)))

# Borrow a large named matrix. Returning it alongside a small product
# should keep the original payload, even if the caller replaces a cell.
large <- matrix(rep(3.5, 2^19), ncol = 8L)
colnames(large) <- LETTERS[1:8]
expected <- crossprod(large)
summarize <- function(m) list(crossprod(m), colMeans(m), m)
jobs <- lapply(1:3, function(i) background(summarize, large))
large[1L, 1L] <- -1
invisible(gc())
for (job in jobs) {
    out <- wait(job)
    stopifnot(identical(out[[1L]], expected), out[[3L]][1L, 1L] == 3.5,
              identical(out[[2L]], colMeans(out[[3L]])),
              thread_info(job)[["adopted_bytes"]] < 8 * length(large))
}
stopifnot(large[1L, 1L] == -1, thread_info()$snapshot_workers == 0L)
cat("Direct matrix products, summaries, reshaping and shared inputs passed\n")
