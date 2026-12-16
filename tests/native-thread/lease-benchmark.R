# Run with the threadpolicy fixture installed by the stock R build.
# Keep the only worker busy so the caller controls every release point.
library(threadpolicy)
options(threads = 1L, threads.direct = FALSE, warn = 2)
invisible(compiler::enableJIT(0L))
busy <- background(repeat {}, shared = FALSE)
while (thread_status(busy) == "queued") {}

measure <- function(n, detach) {
    values <- lapply(seq_len(n), function(i) rep.int(i, 24L))
    cells <- gc()[1L, "used"]
    start <- proc.time()[[3L]]
    f <- background(values)
    capture <- proc.time()[[3L]] - start
    overhead <- gc()[1L, "used"] - cells
    bytes <- n * 24 * 4
    stopifnot(thread_info()$pinned_bytes == bytes)
    start <- proc.time()[[3L]]
    if (detach) native_callback(function() TRUE)
    snapshot <- proc.time()[[3L]] - start
    if (detach) stopifnot(thread_info()$snapshot_bytes == bytes)
    start <- proc.time()[[3L]]
    stopifnot(cancel(f))
    thread_poll()
    release <- proc.time()[[3L]] - start
    stopifnot(thread_info()$pinned_bytes == 0, thread_info()$snapshot_bytes == 0)
    data.frame(vectors = n, detached = detach, extra_ncells = unname(overhead),
               capture_s = capture, snapshot_s = snapshot, release_s = release)
}

invisible(measure(10L, TRUE))
samples <- list()
for (n in c(16384L, 32768L, 65536L)) {
    for (detach in c(FALSE, TRUE)) {
        for (i in seq_len(5L)) samples[[length(samples) + 1L]] <- measure(n, detach)
    }
}
stopifnot(cancel(busy))
write.csv(do.call(rbind, samples), row.names = FALSE)
