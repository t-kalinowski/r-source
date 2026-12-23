# Measure writes with fixed or intermittent reads and a long-running builtin.
args <- commandArgs(TRUE)
stopifnot(length(args) == 2L)
width <- as.integer(args[1L])
work <- args[2L]
stopifnot(width %in% c(1L, 5L), work %in% c("read", "local", "mixed", "sleep"))
options(threads = width, warn = 2)
invisible(compiler::enableJIT(0L))
ready <- new.env(parent = emptyenv())
target <- 0L
payload <- rep.int(0.5, 65536L)
worker <- compiler::cmpfun(function(key, work, data) {
    ready[[key]] <- TRUE
    if (work == "read") repeat { target }
    if (work == "local") { first <- target; repeat {} }
    if (work == "mixed") repeat { target; sum(data) }
    if (work == "sleep") repeat { target; Sys.sleep(1) }
})

# Burst time is the total for 10,000 writes divided by 10,000.
write_many <- compiler::cmpfun(function(n) {
    start <- as.numeric(Sys.time())
    for (i in seq_len(n)) target <<- i
    (as.numeric(Sys.time()) - start) * 1e6 / n
})

# Sum a separate vector between writes. The interval includes clock
# overhead, and measures the delay of one R assignment under load.
write_one <- compiler::cmpfun(function(n, data) {
    times <- numeric(n)
    for (i in seq_len(n)) {
        sum(data)
        start <- as.numeric(Sys.time())
        target <<- i
        times[i] <- as.numeric(Sys.time()) - start
    }
    times * 1e6
})

trial <- function(sample) {
    invisible(gc())
    keys <- paste(sample, seq_len(width))
    jobs <- lapply(keys, function(key) background(worker, key, work, payload))
    for (i in seq_along(keys)) {
        while (is.null(ready[[keys[[i]]]])) {
            thread_poll()
            if (resolved(jobs[[i]])) stop("reader exited before signalling readiness")
        }
    }
    before <- thread_info()
    burst <- write_many(10000L)
    after <- thread_info()
    stopifnot(target == 10000L)
    delay <- write_one(500L, payload)
    stopifnot(target == 500L)
    reads <- vapply(jobs, function(j) thread_info(j)[["lookups"]], 0)
    stopifnot(all(vapply(jobs, cancel, FALSE)))
    for (j in jobs) stopifnot(inherits(tryCatch(wait(j), error = identity), "thread_cancelled"))
    data.frame(work, width, sample, burst, reads = sum(reads),
               updates = after$table_updates - before$table_updates,
               median = median(delay), p95 = unname(quantile(delay, 0.95)),
               p99 = unname(quantile(delay, 0.99)), max = max(delay))
}
write.csv(do.call(rbind, lapply(0:2, trial)), row.names = FALSE, quote = FALSE)
