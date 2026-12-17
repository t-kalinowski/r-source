options(threads = 3L, warn = 2)
direct <- isTRUE(getOption("threads.direct", TRUE))
check <- function(x, fun) {
    force(x)
    force(fun)
    f <- background(fun(x))
    stopifnot(identical(wait(f), fun(x)))
    info <- thread_info(f)
    stopifnot(info[["direct"]] == direct, info[["worker_copy_bytes"]] == 0)
    if (direct) {
        stopifnot(info[["input_shared_bytes"]] == 0, info[["input_snapshot_bytes"]] == 0,
                  info[["result_shared_bytes"]] == 0, info[["result_snapshot_bytes"]] == 0)
    } else stopifnot(info[["input_shared_bytes"]] > 0)
}
x <- rep(c(1, 2, 3, 4, NA_real_, NaN), 1000L)
compare <- function(x) list(x > 0, 1L == x, x <= x, x != TRUE)
cumulative <- function(x) list(cumsum(x), cumprod(x), cummin(x), cummax(x))
moments <- function(x) {
    list(stats::sd(x, na.rm = TRUE), stats::var(x),
         stats::cov(x, x, use = "complete.obs"),
         stats::cor(x, use = "pairwise.complete.obs"))
}
check(x, compare)
check(as.integer(replace(x, is.nan(x), 0)), compare)
check(rep(c(FALSE, TRUE, NA), 1000L), compare)
check(x, cumulative)
check(rep(c(1L, 2L, NA_integer_), 1000L), cumulative)
check(x + 1i, function(z) list(cumsum(z), cumprod(z)))
check(matrix(rep(c(3, 1, 2, 4, 5, 6, NA_real_), 900L), ncol = 3L), moments)
cat("Read-only numeric comparisons, cumulative functions and covariance passed\n")
