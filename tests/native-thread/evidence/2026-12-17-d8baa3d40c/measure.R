# One fresh process per build and width. Warm both workloads before timing.
args <- commandArgs(TRUE)
stopifnot(length(args) == 4L, args[1L] %in% c("stock", "before", "after"))
build <- args[1L]
width <- as.integer(args[2L])
process <- as.integer(args[3L])
stopifnot(width %in% c(1L, 2L, 4L, 8L))
stock <- build == "stock"
options(threads = width, warn = 2L)
invisible(compiler::enableJIT(0L))
increment <- compiler::cmpfun(function(i) i + 1L)
map <- if (stock) lapply else mtlapply
loops <- compiler::cmpfun(function(n) {
    for (i in seq_len(n)) {
        a <- lapply(1:2, identity)
        b <- vapply(1:2, identity, 0L)
        c <- mapply(identity, 1:2, SIMPLIFY = FALSE)
    }
    list(a, b, c)
})

measure <- function(workload, calls) {
    expected <- if (workload == "map") as.list(2:201) else loops(1L)
    rows <- vector("list", 7L)
    for (sample in 0:7) {
        invisible(gc())
        start <- proc.time()
        if (workload == "map") {
            for (i in seq_len(calls)) value <- map(1:200, increment)
        } else if (stock) value <- loops(calls)
        else {
            job <- background(loops, calls)
            value <- wait(job)
        }
        elapsed <- proc.time() - start
        stopifnot(identical(value, expected))
        requests <- lookups <- request_ms <- NA_real_
        if (!stock) {
            pool <- thread_info()
            stopifnot(pool$snapshot_workers == 0L, pool$pending == 0L)
            if (workload == "map") {
                stopifnot(pool$workers == if (width == 1L) 0L else width,
                          pool$live_tasks == 0L)
            } else {
                info <- thread_info(job)
                stopifnot(info[["direct"]] == 1)
                requests <- info[["requests"]]
                lookups <- info[["lookups"]]
                request_ms <- 1000 * info[["request_seconds"]]
                rm(job)
            }
        }
        if (sample) rows[[sample]] <- data.frame(
            process, build, width, workload, calls, sample,
            elapsed_ms = round(1000 * elapsed[["elapsed"]]),
            cpu_ms = round(1000 * sum(elapsed[1:2])),
            requests, lookups, request_ms
        )
    }
    do.call(rbind, rows)
}

samples <- measure("map", 40L)
if (width == 1L) samples <- rbind(samples, measure("loops", 512L))
write.table(samples, args[4L], sep = ",", row.names = FALSE,
            col.names = process == 1L, append = process != 1L)
