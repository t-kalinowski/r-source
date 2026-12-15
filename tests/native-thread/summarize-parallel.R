path <- commandArgs(trailingOnly = TRUE)[[1L]]
widths <- c(0L, 1L, 2L, 4L, 6L, 8L)
read_width <- function(n) {
    results <- read.csv(file.path(path, sprintf("runtime-%d.csv", n)))
    stopifnot(all(results$threads == n))
    results
}
raw <- do.call(rbind, lapply(widths, read_width))
raw$us_per_unit <- 1e6 * raw$elapsed / raw$units
keys <- c("workload", "threads")
summaries <- aggregate(raw[setdiff(names(raw), c(keys, "iteration"))],
                       raw[keys], median)
baseline <- subset(summaries, threads == 0L)
summaries$speedup <- baseline$elapsed[match(summaries$workload, baseline$workload)] /
    summaries$elapsed
write.csv(summaries, file.path(path, "medians.csv"), row.names = FALSE)
print(with(summaries, tapply(us_per_unit, list(workload, threads), identity)), digits = 4)
print(subset(summaries, !is.na(speedup), select = c(workload, threads, elapsed, cpu,
              sum_gc_elapsed, rss_kib, speedup)), row.names = FALSE, digits = 4)
