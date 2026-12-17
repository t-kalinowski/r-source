# Run in one fresh process per build and direction.
args <- commandArgs(TRUE)
stopifnot(length(args) == 3L, args[1L] %in% c("stock", "before", "after"))
build <- args[1L]
process <- as.integer(args[2L])
options(threads = 1L, warn = 2L)
invisible(compiler::enableJIT(0L))
read_list <- compiler::cmpfun(function(e) as.list(e))
apply_identity <- compiler::cmpfun(function(e) eapply(e, identity))

measure <- function(operation, fn, n, calls) {
    values <- setNames(as.list(seq_len(n)), paste0("key", seq_len(n)))
    frame <- list2env(values, parent = emptyenv())
    expected <- as.list(frame)
    samples <- vector("list", 7L)
    for (sample in 0:7) {
        invisible(gc())
        start <- Sys.time()
        if (build == "stock") {
            for (i in seq_len(calls)) result <- fn(frame)
        } else {
            for (i in seq_len(calls)) {
                job <- background(fn, frame)
                result <- wait(job)
            }
        }
        elapsed <- as.numeric(difftime(Sys.time(), start, units = "secs"))
        stopifnot(identical(result, expected))
        requests <- lookups <- peak_roots <- request_ms <- NA_real_
        if (build != "stock") {
            info <- thread_info(job)
            stopifnot(info[["direct"]] == 1L, thread_info()$pending == 0L)
            requests <- info[["requests"]]
            lookups <- info[["lookups"]]
            peak_roots <- info[["peak_roots"]]
            request_ms <- 1000 * info[["request_seconds"]]
        }
        if (sample) samples[[sample]] <- data.frame(
            process, build, operation, n, calls, sample,
            elapsed_ms = 1000 * elapsed, requests, lookups, peak_roots, request_ms
        )
    }
    do.call(rbind, samples)
}

results <- rbind(measure("as.list", read_list, 512L, 10L),
                 measure("eapply", apply_identity, 512L, 10L),
                 measure("as.list", read_list, 4096L, 1L),
                 measure("eapply", apply_identity, 4096L, 1L))
write.table(results, args[3L], sep = ",", row.names = FALSE,
            col.names = process == 1L, append = process != 1L)
