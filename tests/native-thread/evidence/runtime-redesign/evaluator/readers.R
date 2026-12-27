# One warm lapply in a fresh session, with zero or two concurrent readers.
args <- commandArgs(TRUE)
stage <- args[[1L]]
width <- as.integer(args[[2L]])
kind <- args[[3L]]
lib <- normalizePath(file.path(stage, "libR.so"))
stopifnot(width %in% c(0L, 2L), kind %in% c("forced", "unforced"),
          any(endsWith(readLines("/proc/self/maps"), lib)))
options(threads = 2L, warn = 2L)
invisible(compiler::enableJIT(0L))
invisible(gc.time(TRUE))
x <- seq_len(200000L)
# Advance an index or initialize empty integer buckets for each entry.
callback <- compiler::cmpfun(switch(kind,
    forced = function(i) i + 1L,
    unforced = function(i) integer()))
expected <- switch(kind, forced = as.list(x + 1L), unforced = rep(list(integer()), length(x)))
stopifnot(identical(lapply(x[1:2000], callback), expected[1:2000]))

released <- FALSE
reader <- compiler::cmpfun(function() {
    n <- 0
    while (!released) n <- n + 1
    n
})
reads <- function(job) thread_info(job)[["lookups"]]
# The first Linux schedstat field counts just the session thread's CPU time.
session_cpu <- function() scan("/proc/thread-self/schedstat", nmax = 1L, quiet = TRUE) / 1e6
measure <- function() {
    jobs <- lapply(seq_len(width), function(i) background(reader))
    for (job in jobs) {
        initial <- reads(job)
        while (!resolved(job) && reads(job) <= initial) thread_poll()
        stopifnot(!resolved(job))
    }
    invisible(gc())
    before <- thread_info()
    stopifnot(before$pending == width)
    seen <- vapply(jobs, reads, 0)
    gc_start <- gc.time()
    session_start <- session_cpu()
    cpu <- proc.time()
    start <- Sys.time()
    answer <- lapply(x, callback)
    end <- Sys.time()
    cpu <- proc.time() - cpu
    session_ms <- session_cpu() - session_start
    gc_ms <- 1000 * (gc.time() - gc_start)[[3L]]
    progress <- vapply(jobs, reads, 0) - seen
    after <- thread_info()
    released <<- TRUE
    counts <- vapply(jobs, wait, 0)
    stopifnot(after$pending == width, all(progress > 0), all(counts > 0),
              identical(answer, expected), thread_info()$pending == 0L)
    data.frame(stage, width, kind, n = length(x),
               elapsed_ms = 1000 * (as.double(end) - as.double(start)),
               session_ms, process_ms = 1000 * sum(cpu[1:2]), gc_ms,
               lookups = sum(progress), table_updates = after$table_updates - before$table_updates,
               requests = after$session_requests - before$session_requests)
}
write.csv(measure(), row.names = FALSE)
