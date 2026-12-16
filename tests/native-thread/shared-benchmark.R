# Run each width in a fresh Linux process. Zero is stock R.
args <- commandArgs(trailingOnly = TRUE)
stopifnot(length(args) == 1L)
width <- as.integer(args)
stopifnot(width %in% c(0L, 1L, 2L, 4L, 6L, 8L))
options(threads = max(1L, width), threads.direct = TRUE, warn = 2)
invisible(compiler::enableJIT(0))
map <- if (width) mtlapply else lapply
samples <- 5L
records <- list()

record <- function(workload, sample, elapsed, units, jobs = NULL, before = NULL) {
    force(elapsed)
    status <- readLines("/proc/self/status")
    kib <- function(key) {
        field <- status[startsWith(status, paste0(key, ":"))]
        as.double(strsplit(field, "[[:space:]]+")[[1L]][[2L]])
    }
    if (length(jobs)) {
        info <- do.call(rbind, lapply(jobs, thread_info))
        stopifnot(all(info[, "direct"] == 1), all(info[, "input_snapshot_bytes"] == 0),
                  all(info[, "result_snapshot_bytes"] == 0))
    }
    total <- function(key) if (length(jobs)) sum(info[, key]) else NA_real_
    if (width) after <- thread_info()
    delta <- function(key) if (!is.null(before)) after[[key]] - before[[key]] else NA_real_
    records[[length(records) + 1L]] <<- data.frame(
        workload, threads = width, sample, units,
        elapsed_ms = 1000 * elapsed[["elapsed"]], cpu_ms = 1000 * sum(elapsed[1:2]),
        rss_kib = kib("VmRSS"), peak_kib = kib("VmHWM"),
        requests = total("requests"), request_ms = 1000 * total("request_seconds"),
        first_request_us = if (length(jobs)) 1e6 * median(info[, "first_request_seconds"]) else NA_real_,
        collections = total("collections"), collection_ms = 1000 * total("collection_seconds"),
        peak_job_bytes = if (length(jobs)) max(info[, "peak_heap_bytes"]) else NA_real_,
        adopted_bytes = total("adopted_bytes"), park_ms = 1000 * delta("park_seconds"),
        gc_pause_ms = 1000 * delta("gc_pause_seconds"),
        native_pause_ms = 1000 * delta("native_pause_seconds")
    )
}

weight <- 2.5
argument <- compiler::cmpfun(function(n, delta) {
    s <- 0
    for (i in seq_len(n)) s <- s + delta
    s
})
lexical <- compiler::cmpfun(function(n) {
    s <- 0
    for (i in seq_len(n)) s <- s + weight
    s
})
allocate <- compiler::cmpfun(function(n) {
    s <- 0
    for (i in seq_len(n)) {
        z <- list(i, i + 1L)
        s <- s + z[[1L]] + z[[2L]]
    }
    s
})
tiny <- compiler::cmpfun(function(i) i + 1L)

measure <- function(name, fn, n, expected) {
    explicit <- name == "argument"
    sizes <- rep(n, 24L)
    answer <- rep(list(expected), length(sizes))
    submit <- if (explicit) function(n) background(fn, n, weight) else function(n) background(fn, n)
    for (i in 0:samples) {
        invisible(gc())
        start <- proc.time()
        values <- if (explicit) map(sizes, fn, weight) else map(sizes, fn)
        elapsed <- proc.time() - start
        stopifnot(identical(values, answer))
        if (i) record(paste0("map_", name), i, elapsed, length(sizes))
        if (!width) next
        invisible(gc())
        before <- thread_info()
        start <- proc.time()
        jobs <- lapply(sizes, submit)
        values <- lapply(jobs, wait)
        elapsed <- proc.time() - start
        stopifnot(identical(values, answer),
                  all(vapply(jobs, function(j) thread_info(j)[["bytecode"]] == 1, FALSE)))
        if (i) record(paste0("jobs_", name), i, elapsed, length(sizes), jobs, before)
        rm(jobs)
    }
}
measure("argument", argument, 131072L, 131072 * weight)
measure("lexical", lexical, 131072L, 131072 * weight)
measure("allocate", allocate, 16384L, 16384 * (16384 + 2))
for (i in 0:samples) {
    invisible(gc())
    start <- proc.time()
    for (j in 1:40) result <- map(1:200, tiny)
    elapsed <- proc.time() - start
    stopifnot(identical(result, as.list(2:201)))
    if (i) record("map_tiny", i, elapsed, 40L)
}

if (width) {
    echo <- function(x) x
    for (i in seq_len(samples)) {
        invisible(gc())
        start <- proc.time()
        for (j in 1:500) value <- wait(background(echo, j))
        elapsed <- proc.time() - start
        stopifnot(identical(value, 500L))
        record("round_trip", i, elapsed, 500L)
        start <- proc.time()
        jobs <- lapply(1:1000, function(j) background(echo, j))
        submitted <- proc.time()
        values <- lapply(jobs, wait)
        finished <- proc.time()
        stopifnot(identical(values, as.list(1:1000)))
        record("submit", i, submitted - start, length(jobs))
        record("retrieve", i, finished - submitted, length(jobs), jobs)
        rm(jobs)
    }
    # Keep one reader per worker active across a native call and full GC.
    open <- TRUE
    reader <- compiler::cmpfun(function() { while (!open) {} })
    control <- background(reader)
    invisible(wait(control))
    reads <- thread_info(control)[["lookups"]]
    invisible(stats::var(1:10))
    for (i in seq_len(samples)) {
        open <- FALSE
        jobs <- lapply(seq_len(width), function(j) background(reader))
        for (job in jobs) {
            while (!resolved(job) && thread_info(job)[["lookups"]] <= reads) thread_poll()
            stopifnot(!resolved(job))
        }
        before <- thread_info()
        start <- proc.time()
        invisible(stats::var(1:10))
        invisible(gc())
        elapsed <- proc.time() - start
        open <- TRUE
        invisible(lapply(jobs, wait))
        record("joint_gc", i, elapsed, width, before = before)
    }
    x <- rep(3, 4000000L)
    add <- compiler::cmpfun(function(x) x + 2)
    for (i in seq_len(samples)) {
        invisible(gc())
        start <- proc.time()
        jobs <- lapply(1:100, function(j) background(echo, x))
        values <- lapply(jobs, wait)
        elapsed <- proc.time() - start
        stopifnot(all(vapply(values, identical, FALSE, x)),
                  all(vapply(jobs, function(j) thread_info(j)[["adopted_bytes"]] == 0, FALSE)))
        record("borrow_32MB", i, elapsed, length(jobs), jobs)
        start <- proc.time()
        job <- background(add, x)
        value <- wait(job)
        elapsed <- proc.time() - start
        stopifnot(identical(value, x + 2), thread_info(job)[["adopted_bytes"]] >= 8 * length(x))
        record("produce_32MB", i, elapsed, 1L, list(job))
        rm(value, job, jobs, values)
    }
    stopifnot(thread_info()$snapshot_workers == 0L)
}
write.csv(do.call(rbind, records), row.names = FALSE)
