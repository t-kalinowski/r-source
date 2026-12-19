# Separate the amount of work per replicate from the number of replicates.
# Rscript --vanilla tests/native-thread/bootstrap-scaling.R 1 scaling1.csv
args <- commandArgs(TRUE)
stopifnot(length(args) == 2L, exists("mtlapply"))
block <- as.integer(args[1L])
stopifnot(block > 0L)
options(threads.direct = TRUE, warn = 2L)
widths <- c(0L, 1L, 2L, 4L, 6L, 8L)
if (block %% 2L == 0L) widths <- rev(widths)
waiting <- faithful$waiting
resample <- function(i) {
    set.seed(i)
    draw <- sample(minutes, replace = TRUE)
    mean(draw)
}

measure <- function(n, w) {
    inputs <- seq_len(n)
    reference <- lapply(inputs, resample)
    options(threads = max(1L, w))
    map <- if (w) mtlapply else lapply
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
        rows[[i]] <- data.frame(block, size = length(minutes), n, workers = w,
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
    for (w in widths) {
        records[[length(records) + 1L]] <- measure(200L, w)
        if (times == 1L) records[[length(records) + 1L]] <- measure(2000L, w)
    }
}
values <- do.call(rbind, records)
write.csv(values, args[2L], row.names = FALSE)
print(aggregate(cbind(ms, requests, session_requests, cpu_ms, gc_ms) ~ n + size + workers,
                values, median), digits = 4L)
