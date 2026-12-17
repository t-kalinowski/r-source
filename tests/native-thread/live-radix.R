options(threads = 3L, threads.direct = TRUE, warn = 2)
library(threadpolicy)

check <- function(x, y, last, decreasing) {
    list(order(x, y, method = "radix", na.last = last,
               decreasing = c(decreasing, !decreasing)),
         order(y, x, method = "radix", na.last = last),
         sort(x, method = "radix", na.last = last, decreasing = decreasing),
         sort(y, method = "radix", na.last = last, index.return = TRUE))
}
ints <- rep(c(2L, 1L, NA, 2147483647L, -2147483647L, 1L, 2L, 0L), 120)
nums <- rep(c(NaN, NA, -0, +0, 1e-300, -Inf, Inf, 1e300, NA, 2.5), 96)
bool <- rep(c(TRUE, NA, FALSE), 320)
words <- rep(c("z", "aa", "ab", "a", "", NA, "a", "\u00e4"), 120)
more <- rep(c(strrep("a", 1000), "aA", "a", NA, "", "aa"), 160)
inputs <- list(ints, nums, bool, words, more, seq_along(ints))
for (i in seq_along(inputs)) {
    x <- inputs[[i]]
    y <- inputs[[i %% length(inputs) + 1L]]
    jobs <- lapply(list(TRUE, FALSE, NA), function(last)
        background(check, x, y, last, i %% 2L == 0L))
    results <- lapply(jobs, wait)
    if (i == length(inputs) - 1L) stopifnot(!native_materialized(y))
    for (j in 1:3) {
        expected <- check(x, y, c(TRUE, FALSE, NA)[j], i %% 2L == 0L)
        stopifnot(identical(results[[j]], expected))
    }
}
edges <- function(x) list(sort(x), order(x, method = "radix", na.last = NA))
xs <- list(integer(), character(), NA_real_, c(NA, NA), c(NA, NaN),
           c(-0, +0, 0), c(1, 1, 1), factor(c("c", "b", "a")))
stopifnot(identical(mtlapply(xs, edges), lapply(xs, edges)),
          thread_info()$snapshot_workers == 0L)

# Reading compact columns and attaching group boundaries under GC must
# leave the session's copy unexpanded.
collect_groups <- function(x) {
    gctorture2(1L)
    grouping(x)
}
for (x in list(1:50, as.double(1:50), as.character(1:50))) {
    stopifnot(!native_materialized(x))
    result <- wait(background(collect_groups, x))
    stopifnot(!native_materialized(x), identical(result, grouping(x)))
}
cat("Stable shared-heap radix order, mixed keys and missing values passed\n")
