options(threads = 3L, threads.direct = TRUE, warn = 2)
library(threadpolicy)

summarize <- function(x) {
    list(stats::median(x, na.rm = TRUE), sort(x, partial = c(3L, 2L)),
         sort(x, method = "quick", index.return = TRUE),
         sort(x, method = "shell", decreasing = TRUE, na.last = FALSE),
         order(x, seq_along(x), method = "shell", decreasing = TRUE),
         is.unsorted(x, na.rm = TRUE), rank(x, na.last = "keep"))
}
for (x in list(c(4, 9, NA, 3, 4, 0, Inf), c(4L, 9L, 3L, NA, 4L, -1L),
               10:1, as.double(1:9))) {
    before <- native_materialized(x)
    jobs <- list(background(summarize, x), background(compiler::cmpfun(summarize), x))
    answers <- lapply(jobs, wait)
    stopifnot(identical(native_materialized(x), before))
    expected <- summarize(x)
    for (answer in answers) stopifnot(identical(answer, expected))
}
arrange <- function(x) {
    list(sort(x, method = "shell", na.last = TRUE), order(x, method = "shell"),
         rank(x, ties.method = "max"), is.unsorted(x, na.rm = TRUE))
}
xs <- list(c("a", "B", "\u00e4", "z", "a", NA),
           c(1-2i, 1+2i, 1i, NA_complex_),
           c(FALSE, NA, TRUE, FALSE), setNames(c(3, NA, 1, 0), letters[1:4]))
jobs <- lapply(xs, function(x) background(arrange, x))
invisible(gc())
for (i in seq_along(xs)) stopifnot(identical(wait(jobs[[i]]), arrange(xs[[i]])))
stopifnot(thread_info()$snapshot_workers == 0L)
cat("Medians, partial sorting, shell ordering and ranks passed\n")
