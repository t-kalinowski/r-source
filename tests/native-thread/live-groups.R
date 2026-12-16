options(threads = 3L, threads.direct = TRUE, warn = 2)
library(threadpolicy)

grouped <- function(x, g, breaks) {
    bins <- cut(x, breaks, labels = FALSE, include.lowest = TRUE)
    list(split(x, g), lapply(split(x, g), sum, na.rm = TRUE),
         tabulate(bins, nbins = length(breaks)), table(g, bins, useNA = "ifany"),
         findInterval(x, breaks), pmin(x, seq_along(x), na.rm = TRUE),
         pmax(x, -1, na.rm = FALSE))
}
group <- factor(c("b", "b", NA, "a", "b", "a"), levels = c("a", "b", "c"))
for (x in list(6:1, as.double(6:1), c(-Inf, -1, NA, NaN, 5, Inf),
               setNames(1:6, letters[1:6]))) {
    breaks <- as.double(seq_len(length(x)))
    before <- native_materialized(x)
    jobs <- list(background(grouped, x, group, breaks),
                 background(compiler::cmpfun(grouped), x, group, breaks))
    values <- lapply(jobs, wait)
    stopifnot(!native_materialized(breaks), identical(before, native_materialized(x)))
    for (value in values) stopifnot(identical(value, grouped(x, group, breaks)))
}
df <- data.frame(i = 1:6, group = group, label = letters[1:6])
data <- list(df, as.complex(df$i), df$label, as.raw(1:6), as.list(1:6))
stopifnot(identical(mtlapply(data, split, f = group), lapply(data, split, f = group)))
labels <- function(x) list(pmin(x, "b"), pmax(x, "b", na.rm = TRUE))
x <- c("a", "C", "b", NA, "\u00e4")
stopifnot(identical(wait(background(labels, x)), labels(x)),
          thread_info()$snapshot_workers == 0L)
cat("Data frame and vector splitting, group counts, intervals and extrema passed\n")
