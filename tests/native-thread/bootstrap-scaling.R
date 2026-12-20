# Separate the amount of work per replicate from the number of replicates.
# Optionally pass a run number and CSV filename to keep the raw observations.
args <- commandArgs(TRUE)
stopifnot(length(args) %in% c(0L, 2L), exists("mtlapply"))
block <- if (length(args)) as.integer(args[1L]) else 1L
stopifnot(block > 0L)
options(warn = 2L)
widths <- 0:5
if (block %% 2L == 0L) widths <- rev(widths)
waiting <- faithful$waiting
resample <- function(i) {
    set.seed(i)
    draw <- sample(minutes, replace = TRUE)
    mean(draw)
}

# A map at width one is serial R. With one input in a two-worker pool,
# one worker runs the whole loop while the session waits. The timing
# includes that single dispatch and the return of the list.
one_worker <- function(inputs, fun) {
    run <- function(item) lapply(item[[1L]], item[[2L]])
    mtlapply(list(list(inputs, fun)), run)[[1L]]
}

measure <- function(n, w, method) {
    inputs <- seq_len(n)
    reference <- lapply(inputs, resample)
    options(threads = if (method == "worker") 2L else max(1L, w))
    map <- switch(method, lapply = lapply, mtlapply = mtlapply, worker = one_worker)
    stopifnot(identical(map(inputs, resample), reference))
    rows <- vector("list", 5L)
    for (i in seq_along(rows)) {
        invisible(gc())
        start <- thread_info()
        cpu <- proc.time()
        t0 <- as.numeric(Sys.time())
        result <- map(inputs, resample)
        ms <- (as.numeric(Sys.time()) - t0) * 1000
        cpu <- proc.time() - cpu
        end <- thread_info()
        stopifnot(identical(result, reference))
        rows[[i]] <- data.frame(block, size = length(minutes), n, workers = w, method,
            iteration = i, ms, cpu_ms = 1000 * sum(cpu[1:2]),
            requests = end$requests - start$requests,
            session_requests = end$session_requests - start$session_requests,
            gc_ms = 1000 * (end$gc_pause_seconds - start$gc_pause_seconds))
    }
    do.call(rbind, rows)
}

records <- list()
for (times in c(1L, 4L, 16L, 64L)) {
    minutes <- rep.int(waiting, times)
    for (n in if (times == 1L) c(200L, 2000L) else 200L) {
        for (w in widths)
            records[[length(records) + 1L]] <- measure(n, w, if (w) "mtlapply" else "lapply")
        records[[length(records) + 1L]] <- measure(n, 1L, "worker")
    }
}
values <- do.call(rbind, records)
if (length(args)) write.csv(values, args[2L], row.names = FALSE)
med <- aggregate(ms ~ n + size + workers, subset(values, method != "worker"), median)
med <- med[order(med$n, med$size, med$workers), ]
rows <- unique(with(med, paste(n, "x", size)))
times <- matrix(med$ms, nrow = length(rows), byrow = TRUE,
                dimnames = list(rows, c("lapply", sort(widths[widths > 0L]))))
cat("Resamples x observations, median ms after warmup\n")
print(round(times, 2))
cat("\nSpeedup vs lapply in this R build (above 1 is faster)\n")
print(round(times[, 1L] / times, 2))
cat("\nOne worker running lapply, median ms including dispatch and return\n")
control <- aggregate(ms ~ n + size, subset(values, method == "worker"), median)
print(control[order(control$n, control$size), ], row.names = FALSE)
