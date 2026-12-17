# Keep the completed futures alive and time only subscriptions and polling.
args <- commandArgs(TRUE)
stopifnot(length(args) == 3L, args[1L] %in% c("before", "after"))
build <- args[1L]
process <- as.integer(args[2L])
options(threads = 1L, warn = 2L)
invisible(compiler::enableJIT(0L))
completed <- lapply(1:4096, function(i) background(identity, i))
stopifnot(identical(vapply(completed, wait, 0L), 1:4096),
          thread_info()$pending == 0L, thread_info()$snapshot_workers == 0L)

measure <- compiler::cmpfun(function(n, distinct) {
    events <- thread_events()
    jobs <- if (distinct) completed[seq_len(n)] else rep(completed[1L], n)
    expected <- as.list(seq_len(n))
    samples <- vector("list", 7L)
    for (sample in 0:7) {
        initial <- gc(reset = TRUE)[, "used"]
        start <- as.numeric(Sys.time())
        for (i in seq_len(n)) events$add(jobs[[i]], i)
        added <- as.numeric(Sys.time())
        result <- events$poll()
        end <- as.numeric(Sys.time())
        peak <- gc()[, "max used"] - initial
        stopifnot(events$pending() == 0L, length(result) == n)
        if (distinct) stopifnot(identical(sort(unlist(result)), seq_len(n)))
        else stopifnot(identical(result, expected))
        if (sample) samples[[sample]] <- data.frame(
            process, build, registrations = n, futures = if (distinct) n else 1L,
            sample, add_ms = 1000 * (added - start), poll_ms = 1000 * (end - added),
            ncells = peak[["Ncells"]], vcells = peak[["Vcells"]]
        )
    }
    do.call(rbind, samples)
})

samples <- rbind(measure(1024L, FALSE), measure(1024L, TRUE),
                 measure(4096L, FALSE), measure(4096L, TRUE))
write.table(samples, args[3L], sep = ",", row.names = FALSE,
            col.names = process == 1L, append = process != 1L)
