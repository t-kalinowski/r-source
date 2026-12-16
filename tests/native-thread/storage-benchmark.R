# Compare two native-thread builds in fresh processes on a 64-bit host.
# The caller and worker collectors report local vector cells. The pool
# counters report bridge storage separately, including main-owned copies.
options(threads = 1L, threads.direct = FALSE, warn = 2)
stopifnot(.Machine$sizeof.pointer == 8L)
used <- function() gc()[2L, "used"]
reap <- function() {
    invisible(gc())
    thread_poll()
    thread_info()
}

sparse_strings <- function(n) {
    x <- sprintf("row-%07d", seq_len(n))
    baseline <- wait(background(used()))
    job <- background({
        first <- x[[1L]]
        last <- x[[n]]
        list(first, last, used() - baseline, x)
    })
    wait_any(list(job))
    before <- used()
    answer <- wait(job)
    y <- answer[[4L]]
    first <- y[[1L]]
    last <- y[[n]]
    delta <- used() - before
    stopifnot(identical(answer[1:2], list(first, last)),
              first == x[[1L]], last == x[[n]])
    c(worker_string_vcells = answer[[3L]], caller_string_vcells = delta)
}

join <- function(n) {
    before <- reap()
    x <- mtlapply(seq_len(n), as.double)
    after <- reap()
    stopifnot(x[[1L]] == 1, x[[n]] == n, after$live_tasks == 0L)
    c(caller_join_bytes = after$snapshot_bytes - before$snapshot_bytes)
}

status <- function(n) {
    parent <- background(lapply(seq_len(n), function(i) list(i)))
    invisible(wait_any(list(parent)))
    baseline <- wait(background(used()))
    probe <- background({
        stopifnot(resolved(parent), thread_status(parent) == "succeeded")
        delta <- used() - baseline
        list(delta, wait(parent)[[n]][[1L]])
    })
    result <- wait(probe)
    stopifnot(identical(result[[2L]], n))
    c(worker_status_vcells = result[[1L]])
}

slice <- function(n) {
    # Hold one of two workers. Seven small batches precede the only
    # large one on the other worker, so its GC peak is comparable.
    gate <- background(repeat {}, shared = FALSE)
    on.exit({
        stopifnot(cancel(gate))
        tryCatch(wait(gate), thread_cancelled = function(e) NULL)
    })
    while (thread_status(gate) == "queued") {}
    x <- vector("list", 8L)
    x[[8L]] <- lapply(seq_len(n), function(i) list(i))
    before <- wait(background(gc(reset = TRUE)[2L, "max used"]))
    peaks <- mtlapply(x, function(value) {
        if (is.null(value)) gc()[2L, "max used"]
        else value[[length(value)]][[1L]]
    })
    stopifnot(identical(peaks[[8L]], n))
    c(worker_slice_peak_vcells = max(unlist(peaks[1:7])) - before)
}

measure <- function(i) {
    options(threads = 1L)
    strings <- sparse_strings(262147L)
    dependency <- status(131072L)
    options(threads = 2L)
    batches <- join(262147L)
    slices <- slice(131072L)
    c(iteration = i, strings, dependency, batches, slices)
}
invisible(measure(0L))
write.csv(do.call(rbind, lapply(1:5, measure)), stdout(), row.names = FALSE)
