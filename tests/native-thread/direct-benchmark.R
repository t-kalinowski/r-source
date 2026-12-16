# One process per width. Width zero is ordinary lapply on either build.
args <- commandArgs(trailingOnly = TRUE)
stopifnot(length(args) == 1L)
width <- as.integer(args)
stopifnot(width %in% c(0L, 1L, 2L, 4L, 6L, 8L))
options(threads = max(width, 1L), warn = 2)
invisible(compiler::enableJIT(0))
add <- compiler::cmpfun(function(n, weight) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    total
})
sizes <- rep(131072L, 12L)
expected <- as.list(sizes * 2.5)

batch <- function() {
    start <- proc.time()
    if (width == 0L) {
        results <- lapply(sizes, add, 2.5)
    } else {
        jobs <- lapply(sizes, function(n) background(add, n, 2.5))
        results <- lapply(jobs, wait)
    }
    elapsed <- proc.time() - start
    stopifnot(identical(results, expected))
    if (width > 0L) {
        for (job in jobs) {
            info <- thread_info(job)
            stopifnot(info[["direct"]] == 1, info[["bytecode"]] == 1)
        }
    }
    c(elapsed_ms = elapsed[["elapsed"]] * 1000,
      cpu_ms = sum(elapsed[1:2]) * 1000)
}

invisible(batch())
times <- t(replicate(7L, rowMeans(replicate(5L, batch()))))
write.csv(data.frame(threads = width, sample = seq_len(nrow(times)), times),
          row.names = FALSE)
