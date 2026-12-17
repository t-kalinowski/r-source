# Each process measures one evaluator at a fixed width.
args <- commandArgs(TRUE)
stopifnot(length(args) == 5L, args[1L] %in% c("stock", "direct", "snapshot"))
mode <- args[1L]
width <- as.integer(args[2L])
build <- args[3L]
process <- as.integer(args[4L])
stopifnot(width %in% c(1L, 2L, 4L, 8L))
options(threads = width, threads.direct = mode == "direct", warn = 2)
invisible(compiler::enableJIT(0L))
map <- if (mode == "stock") lapply else mtlapply
increment <- compiler::cmpfun(function(i) i + 1L)
count <- compiler::cmpfun(function(n) {
    s <- 0
    for (i in seq_len(n)) s <- s + 1
    s
})

measure <- function(name, x, fun, expected, calls = 1L) {
    stopifnot(identical(map(x, fun), expected))
    samples <- vector("list", 7L)
    for (i in seq_along(samples)) {
        invisible(gc())
        if (mode != "stock") {
            thread_poll()
            stopifnot(thread_info()$live_tasks == 0L)
        }
        initial <- gc(reset = TRUE)[, "used"]
        start <- proc.time()
        for (j in seq_len(calls)) value <- map(x, fun)
        elapsed <- proc.time() - start
        stopifnot(identical(value, expected))
        retained <- NA_integer_
        if (mode != "stock") {
            pool <- thread_info()
            stopifnot(pool$pending == 0L,
                      pool$workers == if (width == 1L) 0L else width,
                      pool$snapshot_workers == if (mode == "snapshot") width else 0L)
            retained <- pool$live_tasks
        }
        peak <- gc()[, "max used"] - initial
        samples[[i]] <- data.frame(
            process, build, mode, width, workload = name, calls, sample = i,
            elapsed_ms = round(1000 * elapsed[["elapsed"]]),
            cpu_ms = round(1000 * sum(elapsed[1:2])), retained,
            ncells = peak[["Ncells"]], vcells = peak[["Vcells"]]
        )
    }
    do.call(rbind, samples)
}

even <- rep(16384L, 192L)
front <- rep(c(65536L, 0L), c(48L, 144L))
stopifnot(sum(even) == sum(front))
samples <- rbind(
    measure("tiny", 1:200, increment, as.list(2:201), 40L),
    measure("even", even, count, as.list(as.double(even))),
    measure("front", front, count, as.list(as.double(front)))
)
write.table(samples, args[5L], sep = ",", row.names = FALSE,
            col.names = process == 1L, append = process != 1L)
