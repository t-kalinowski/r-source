# Start a fresh Rscript for each width. Do not dispatch mean() in the
# caller until the worker-only measurements are complete.
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L, exists("mtlapply"))
width <- as.integer(args[1L])
stopifnot(width > 1L)
options(threads = width, threads.direct = TRUE, warn = 2L)
minutes <- faithful$waiting
resample <- function(i) {
    set.seed(i)
    draw <- sample(minutes, replace = TRUE)
    mean(draw)
}

record <- function(phase, i) {
    before <- thread_info()
    t0 <- as.numeric(Sys.time())
    values <- mtlapply(1:200, resample)
    ms <- 1000 * (as.numeric(Sys.time()) - t0)
    after <- thread_info()
    counts <- data.frame(workers = width, phase, iteration = i, ms,
        requests = after$requests - before$requests,
        session_requests = after$session_requests - before$session_requests)
    list(values = values, counts = counts)
}

runs <- list(record("first", 1L))
for (i in 1:5) runs[[i + 1L]] <- record("repeat", i)
reference <- lapply(1:200, resample)
for (i in 1:5) runs[[i + 6L]] <- record("after_serial", i)
for (run in runs) stopifnot(identical(run$values, reference))
write.csv(do.call(rbind, lapply(runs, "[[", "counts")), row.names = FALSE)
