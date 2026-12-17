# One fresh R process per build and direction.
args <- commandArgs(TRUE)
stopifnot(length(args) == 3L, args[1L] %in% c("stock", "before", "after"))
build <- args[1L]
process <- as.integer(args[2L])
options(threads = 1L, warn = 2L)
invisible(compiler::enableJIT(0L))

measure <- function(n, missing) {
    keys <- paste0("key", seq_len(n))
    values <- setNames(as.list(seq_len(n)), keys)
    if (missing) values[1L] <- list(NULL)
    frame <- list2env(if (missing) values[-1L] else values, parent = emptyenv())
    samples <- vector("list", 7L)
    for (sample in 0:7) {
        invisible(gc())
        start <- Sys.time()
        if (build == "stock") {
            result <- if (missing) mget(keys, frame, ifnotfound = list(NULL))
                      else mget(keys, frame)
        } else {
            job <- if (missing) background(mget, keys, frame, ifnotfound = list(NULL))
                   else background(mget, keys, frame)
            result <- wait(job)
        }
        elapsed <- 1000 * as.numeric(difftime(Sys.time(), start, units = "secs"))
        stopifnot(identical(result, values))
        requests <- peak_roots <- request_ms <- NA_real_
        if (build != "stock") {
            info <- thread_info(job)
            stopifnot(info[["direct"]] == 1L, thread_info()$pending == 0L)
            requests <- info[["requests"]]
            peak_roots <- info[["peak_roots"]]
            request_ms <- 1000 * info[["request_seconds"]]
            rm(job)
        }
        if (sample) samples[[sample]] <- data.frame(
            process, build, n, missing, sample, elapsed_ms = elapsed, requests,
            peak_roots, request_ms
        )
    }
    do.call(rbind, samples)
}

results <- rbind(measure(512L, FALSE), measure(512L, TRUE),
                 measure(4096L, FALSE), measure(4096L, TRUE))
write.table(results, args[3L], sep = ",", row.names = FALSE,
            col.names = process == 1L, append = process != 1L)
