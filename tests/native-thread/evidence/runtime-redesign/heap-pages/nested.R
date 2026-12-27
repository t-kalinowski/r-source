args <- as.integer(commandArgs(TRUE))
stopifnot(length(args) > 0L, all(args >= 0L))
options(threads = 1L, warn = 2L)
invisible(compiler::enableJIT(0L))

# Only the deepest invocation runs. Its parents are all waiting for a
# child on this same worker when the caller measures the process.
nested <- function(n) {
    if (n > 0L) return(wait(background(nested, n - 1L)))
    gate$ready <- TRUE
    while (is.null(gate$go)) {}
    42L
}
stamp <- function() as.numeric(Sys.time())
memory <- function() {
    lines <- readLines("/proc/self/status")
    as.numeric(sub("^\\S+:\\s*([0-9]+).*", "\\1",
        lines[match(c("VmSize", "VmRSS", "VmHWM"), sub(":.*", "", lines))]))
}
measure <- function(n) {
    invisible(gc(reset = TRUE))
    gate <<- new.env(parent = emptyenv())
    start <- stamp()
    root <- background(nested, n)
    while (is.null(gate$ready) && !resolved(root)) thread_poll()
    if (resolved(root)) stop(wait(root))
    ready <- stamp()
    before <- thread_info()
    start_gc <- stamp()
    invisible(gc())
    end_gc <- stamp()
    after <- thread_info()
    parked <- memory()
    end <- stamp()
    gate$go <- TRUE
    stopifnot(identical(wait(root), 42L))
    finish <- stamp()
    invisible(gc())
    thread_poll()
    data.frame(depth = n, ready_ms = (ready - start) * 1e3,
               gc_ms = (end_gc - start_gc) * 1e3,
               stop_ms = 1e3 * (after$gc_wait_seconds - before$gc_wait_seconds),
               pause_ms = 1e3 * (after$gc_pause_seconds - before$gc_pause_seconds),
               resumed_ms = (finish - end) * 1e3, virtual_kib = parked[1L],
               rss_kib = parked[2L], peak_kib = parked[3L], idle_kib = memory()[2L])
}
invisible(measure(0L))
write.csv(do.call(rbind, lapply(args, measure)), row.names = FALSE)
