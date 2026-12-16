# Run in a fresh Rscript on Linux. Each width is measured in its own
# process so RSS is independent of previously requested pool sizes.
options(warn = 2, threads.direct = FALSE)
args <- commandArgs(trailingOnly = TRUE)
iterations <- if (length(args)) as.integer(args[[1L]]) else 500000L
width <- if (length(args) > 1L) as.integer(args[[2L]]) else 4L
stopifnot(width %in% c(0L, 1L, 2L, 4L, 6L, 8L))
repeats <- 5L
jobs <- 24L
options(threads = max(1L, width))
map <- if (width) mtlapply else lapply
records <- list()

resident <- function() {
    lines <- readLines("/proc/self/status", warn = FALSE)
    value <- function(key) {
        field <- lines[startsWith(lines, paste0(key, ":"))]
        as.double(strsplit(trimws(field), "[[:space:]]+")[[1L]][2L])
    }
    c(value("VmRSS"), value("VmHWM"))
}

record <- function(kind, iteration, elapsed, units = 1L, gc_elapsed = NA_real_,
                   info = NULL) {
    force(elapsed)
    mem <- resident()
    records[[length(records) + 1L]] <<- data.frame(
        workload = kind, threads = width, iteration = iteration, units = units,
        elapsed = elapsed[["elapsed"]], cpu = sum(elapsed[1:2]),
        sum_gc_elapsed = gc_elapsed, rss_kib = mem[1L], peak_rss_kib = mem[2L],
        shared_input = if (is.null(info)) NA_real_ else info[["input_shared_bytes"]],
        copied_input_and_metadata = if (is.null(info)) NA_real_ else info[["input_snapshot_bytes"]],
        shared_result = if (is.null(info)) NA_real_ else info[["result_shared_bytes"]],
        copied_result_and_metadata = if (is.null(info)) NA_real_ else info[["result_snapshot_bytes"]],
        worker_copy = if (is.null(info)) NA_real_ else info[["worker_copy_bytes"]]
    )
}

allocate <- function(i, force_gc) {
    before <- gc.time(TRUE)
    total <- 0
    for (j in seq_len(30000L)) {
        v <- rep.int(as.double(i + j), 128L)
        total <- total + sum(v)
    }
    if (force_gc) gc()
    list(total, (gc.time(FALSE) - before)[[3L]])
}

if (width) {
    startup <- system.time(stopifnot(identical(wait(background(1L)), 1L)))
    record("startup", 1L, startup)
}
# Compile the same function in the main interpreter for both builds.
ordinary <- function(id, n) {
    value <- 0
    for (i in seq_len(n)) value <- value + (i %% 97L)
    value + id
}
reference <- lapply(seq_len(jobs), ordinary, n = iterations)
stopifnot(identical(map(seq_len(jobs), ordinary, n = iterations), reference))
for (i in seq_len(repeats)) {
    elapsed <- system.time(values <- map(seq_len(jobs), ordinary, n = iterations))
    stopifnot(identical(values, reference))
    record("loop", i, elapsed, jobs)
}

tiny <- function(i) i + 1L
batches <- function(n) {
    for (j in seq_len(n)) value <- map(seq_len(200L), tiny)
    value
}
stopifnot(identical(batches(1L), as.list(2:201)))
for (i in seq_len(repeats)) {
    elapsed <- system.time(values <- batches(100L))
    stopifnot(identical(values, as.list(2:201)))
    record("map_200", i, elapsed, 100L)
}

# Compare allocation pressure with and without one full collection per job.
invisible(lapply(1:2, allocate, FALSE))
for (force_gc in c(FALSE, TRUE)) {
    name <- if (force_gc) "allocate_and_collect" else "allocate"
    expected <- 128 * (30000 * seq_len(jobs) + 30000 * 30001 / 2)
    invisible(map(seq_len(jobs), allocate, force_gc))
    for (i in seq_len(repeats)) {
        elapsed <- system.time(values <- map(seq_len(jobs), allocate, force_gc))
        stopifnot(identical(vapply(values, `[[`, 0, 1L), expected))
        record(name, i, elapsed, jobs, sum(vapply(values, `[[`, 0, 2L)))
    }
}

if (width) {
    round_trips <- function(n) {
        for (i in seq_len(n)) stopifnot(identical(wait(background(42L)), 42L))
    }
    submissions <- function(n, i) {
        elapsed <- system.time(futures <- lapply(seq_len(n), function(x) background(x)))
        results <- system.time(values <- vapply(futures, wait, 0L), gcFirst = FALSE)
        stopifnot(identical(values, seq_len(n)))
        record("submit", i, elapsed, n)
        record("retrieve", i, results, n)
    }
    round_trips(5L)
    for (i in seq_len(repeats)) {
        record("round_trip", i, system.time(round_trips(1000L)), 1000L)
        submissions(2000L, i)
        gc()
        thread_poll()
    }

    # Return the same 32 MB vector by reference, then force an input
    # snapshot like the one used by native event callbacks.
    x <- rep(3, 4000000L)
    transfer <- function(share, i) {
        n <- if (share) 250L else 1L
        elapsed <- system.time(for (j in seq_len(n)) {
            f <- background(x, shared = share)
            y <- wait(f)
        })
        info <- thread_info(f)
        stopifnot(identical(x, y), info[["result_shared_bytes"]] == 8 * length(x),
                  info[["worker_copy_bytes"]] == 0,
                  info[["input_shared_bytes"]] == share * 8 * length(x))
        record(if (share) "share" else "copy", i, elapsed, n, info = info)
    }
    for (share in c(TRUE, FALSE))
        for (i in seq_len(repeats)) {
            transfer(share, i)
            gc()
            thread_poll()
        }

    produce <- function(i) {
        elapsed <- system.time({
            f <- background(x + 2)
            y <- wait(f)
        })
        info <- thread_info(f)
        stopifnot(length(y) == length(x), all(y == 5),
                  info[["input_shared_bytes"]] == 8 * length(x),
                  info[["result_shared_bytes"]] == 8 * length(x),
                  info[["worker_copy_bytes"]] == 0)
        record("produce", i, elapsed, info = info)
    }
    for (i in seq_len(repeats)) produce(i)

    # Reuse the string index in further submissions while the first
    # future retains the original immutable byte spans.
    words <- sprintf("entry-%06d", seq_len(200000L))
    first <- system.time({
        f <- background(words)
        y <- wait(f)
    })
    stopifnot(identical(y, words))
    record("character_index", 1L, first, info = thread_info(f))
    count <- 512L
    for (i in seq_len(repeats)) {
        elapsed <- system.time({
            futures <- lapply(seq_len(count), function(j) background(words))
            results <- lapply(futures, wait)
        })
        info <- thread_info(futures[[1L]])
        stopifnot(identical(results[[count]], words),
                  info[["input_shared_bytes"]] == 13 * length(words),
                  info[["input_snapshot_bytes"]] < 20000)
        record("character_reuse", i, elapsed, count, info = info)
    }
}
write.csv(do.call(rbind, records), stdout(), row.names = FALSE)
