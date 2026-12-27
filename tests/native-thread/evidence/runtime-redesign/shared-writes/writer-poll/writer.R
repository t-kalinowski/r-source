# Time session assignments while workers read the same binding.
args <- commandArgs(TRUE)
width <- as.integer(args[1L])
work <- args[2L]
profile <- args[3L]
tail_run <- profile == "tail"
count <- profile == "counts"
stopifnot(length(args) == 3L + tail_run, width %in% c(1L, 2L, 5L),
          work %in% c("read", "mixed"), profile %in% c("full", "tail", "counts"))
burst_n <- if (tail_run) 100000L else 10000L
single_n <- if (tail_run) 2000L else 500L
if (tail_run) delays <- vector("list", 3L)
options(threads = width, warn = 2)
invisible(compiler::enableJIT(0L))
ready <- new.env(parent = emptyenv())
target <- 0L
payload <- rep.int(0.5, 65536L)
worker <- compiler::cmpfun(function(key, work, data) {
    ready[[key]] <- TRUE
    if (work == "read") repeat { target }
    if (work == "mixed") repeat { target; sum(data) }
})

# Report microseconds per assignment over the entire burst.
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

# Lookups include all reads of shared bindings in the loop. Time each
# worker's counter separately so a context switch between samples
# does not silently extend only one side of a shared denominator.
snapshot <- function(jobs) {
    vapply(jobs, function(j) c(as.numeric(Sys.time()), thread_info(j)[["lookups"]],
                               as.numeric(Sys.time())), numeric(3L))
}

rate <- function(start, end) {
    elapsed <- ((end[1L, ] - start[1L, ]) + (end[3L, ] - start[3L, ])) / 2
    reads <- end[2L, ] - start[2L, ]
    stopifnot(all(reads >= 0), all(elapsed > 0))
    c(sum(reads), sum(reads / elapsed), mean(elapsed))
}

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
    start <- snapshot(jobs)
    cpu <- proc.time()
    burst <- write_many(burst_n)
    burst_cpu <- proc.time() - cpu
    finish <- snapshot(jobs)
    after <- thread_info()
    stopifnot(target == burst_n)
    if (count) invisible(thread_info())
    first <- snapshot(jobs)
    cpu <- proc.time()
    delay <- write_one(single_n, payload)
    single_cpu <- proc.time() - cpu
    last <- snapshot(jobs)
    if (count) invisible(thread_info())
    stopifnot(target == single_n)
    stopifnot(all(vapply(jobs, cancel, FALSE)))
    for (j in jobs)
        stopifnot(inherits(tryCatch(wait(j), error = identity), "thread_cancelled"))
    if (tail_run) delays[[sample + 1L]] <<- delay
    b <- rate(start, finish)
    s <- rate(first, last)
    data.frame(work, width, sample, burst_n, single_n, burst,
               burst_cpu_ms = sum(burst_cpu[1:2]) * 1000,
               burst_lookups = b[1L], burst_per_s = b[2L], burst_window = b[3L],
               single_cpu_ms = sum(single_cpu[1:2]) * 1000,
               single_lookups = s[1L], single_per_s = s[2L], single_window = s[3L],
               updates = after$table_updates - before$table_updates,
               median = median(delay), p95 = unname(quantile(delay, 0.95)),
               p99 = unname(quantile(delay, 0.99)), max = max(delay))
}
write.csv(do.call(rbind, lapply(0:2, trial)), row.names = FALSE, quote = FALSE)
if (tail_run) {
    names(delays) <- c("warmup", "first", "second")
    write.csv(as.data.frame(delays), args[4L], row.names = FALSE, quote = FALSE)
}
