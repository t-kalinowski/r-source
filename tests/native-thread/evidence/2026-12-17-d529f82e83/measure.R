# Compare stock lapply, serial mtlapply and three four-worker builds.
args <- commandArgs(trailingOnly = TRUE)
stopifnot(length(args) == 3L, args[1L] %in% c("stock", "serial", "1", "2", "4"))
kind <- args[1L]
width <- if (kind %in% c("stock", "serial")) 1L else 4L
options(threads = width, threads.direct = TRUE, warn = 2)
invisible(compiler::enableJIT(0L))
map <- if (kind == "stock") lapply else mtlapply
increment <- compiler::cmpfun(function(i) i + 1L)
count <- compiler::cmpfun(function(n) {
    s <- 0
    for (i in seq_len(n)) s <- s + 1
    s
})

measure <- function(name, x, fun, expected, calls = 1L) {
    stopifnot(identical(map(x, fun), expected))
    rows <- vector("list", 7L)
    for (i in seq_along(rows)) {
        invisible(gc())
        start <- proc.time()
        for (j in seq_len(calls)) value <- map(x, fun)
        elapsed <- proc.time() - start
        stopifnot(identical(value, expected))
        if (kind != "stock") {
            pool <- thread_info()
            stopifnot(pool$pending == 0L, pool$snapshot_workers == 0L,
                      pool$workers == if (width == 1L) 0L else width)
        }
        rows[[i]] <- data.frame(
            process = as.integer(args[2L]), build = kind, workload = name, sample = i, calls,
            elapsed_ms = round(1000 * elapsed[["elapsed"]]), cpu_ms = round(1000 * sum(elapsed[1:2]))
        )
    }
    do.call(rbind, rows)
}

even <- rep(16384L, 192L)
front <- rep(c(65536L, 0L), c(48L, 144L))
striped <- rep(c(65536L, 0L, 0L, 0L), 48L)
stopifnot(sum(even) == sum(front), sum(even) == sum(striped))
results <- rbind(
    measure("tiny", 1:200, increment, as.list(2:201), 40L),
    measure("even", even, count, as.list(as.double(even))),
    measure("front", front, count, as.list(as.double(front))),
    measure("striped", striped, count, as.list(as.double(striped)))
)
write.table(results, args[3L], sep = ",", row.names = FALSE,
            col.names = args[2L] == "1", append = args[2L] != "1")
