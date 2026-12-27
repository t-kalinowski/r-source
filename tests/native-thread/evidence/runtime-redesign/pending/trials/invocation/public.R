# Compare ordinary argument forcing, ignored arguments and two-input lapply().
args <- commandArgs(TRUE)
width <- as.integer(args[[1L]])
reverse <- as.logical(args[[2L]])
dll <- normalizePath(Sys.getenv("EXPECTED_LIBR"), mustWork = TRUE)
stopifnot(width %in% c(0L, 2L), any(endsWith(readLines("/proc/self/maps"), dll)))
options(warn = 2L, threads = 2L)
invisible(compiler::enableJIT(0L))
invisible(gc.time(TRUE))

forced <- function(x) x
ignored <- function(x) 1L
loop <- function(n, f) {
    for (i in seq_len(n - 1L)) f(i)
    f(n)
}
tiny <- compiler::cmpfun(function(n, f) {
    for (i in seq_len(n - 1L)) lapply(1:2, f)
    lapply(1:2, f)
})
compiled <- compiler::cmpfun(loop)
cases <- list(
    interpreted_forced = list(loop, forced, 200000L, 200000L),
    interpreted_ignored = list(loop, ignored, 200000L, 1L),
    compiled_forced = list(compiled, compiler::cmpfun(forced), 200000L, 200000L),
    compiled_ignored = list(compiled, compiler::cmpfun(ignored), 200000L, 1L),
    tiny = list(tiny, identity, 20000L, list(1L, 2L))
)

released <- FALSE
reader <- compiler::cmpfun(function() {
    n <- 0
    while (!released) n <- n + 1
    n
})
reads <- function(job) thread_info(job)[["lookups"]]
cpu <- function() scan("/proc/thread-self/schedstat", nmax = 1L, quiet = TRUE)
measure <- function(name) {
    spec <- cases[[name]]
    run <- spec[[1L]]
    f <- spec[[2L]]
    n <- spec[[3L]]
    invisible(run(2000L, f))
    invisible(gc())
    seen <- vapply(jobs, reads, 0)
    gc_start <- gc.time()
    start_cpu <- cpu()
    start <- Sys.time()
    answer <- run(n, f)
    end <- Sys.time()
    used <- cpu() - start_cpu
    gc_ms <- 1000 * (gc.time() - gc_start)[[3L]]
    progress <- vapply(jobs, reads, 0) - seen
    stopifnot(identical(answer, spec[[4L]]), all(progress > 0))
    data.frame(name, n, cpu_ns = used / n,
               elapsed_ns = 1e9 * (as.double(end) - as.double(start)) / n,
               gc_ms, lookups = sum(progress))
}

jobs <- lapply(seq_len(width), function(i) background(reader))
for (job in jobs) {
    initial <- reads(job)
    while (!resolved(job) && reads(job) <= initial) thread_poll()
    stopifnot(!resolved(job))
}
order <- names(cases)
if (reverse) order <- rev(order)
rows <- lapply(order, measure)
if (width > 0L) {
    stopifnot(thread_info()$pending == width)
    released <- TRUE
    stopifnot(all(vapply(jobs, wait, 0) > 0), thread_info()$pending == 0L)
}
write.csv(do.call(rbind, rows), row.names = FALSE)
