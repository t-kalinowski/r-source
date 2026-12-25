# Keep an old value alive while the session replaces its only binding.
options(threads = 5L, warn = 2)
invisible(compiler::enableJIT(0L))
make_record <- function(i) list(i, rep.int(i, 1024L))
read_records <- compiler::cmpfun(function(key, final, ready) {
    first <- record
    ready[[key]] <- TRUE
    seen <- 0L
    repeat {
        value <- record
        i <- value[[1L]]
        x <- value[[2L]]
        if (x[[1L]] != i || x[[1024L]] != i)
            stop("inconsistent read")
        seen <- seen + 1L
        if (i == final) break
    }
    list(first, value, seen)
})

for (round in 1:3) {
    record <- make_record(0L)
    ready <- new.env(parent = emptyenv())
    keys <- as.character(1:5)
    jobs <- lapply(keys, function(key) background(read_records, key, 1025L, ready))
    while (length(ready) < length(jobs)) {
        thread_poll()
        if (any(vapply(jobs, resolved, FALSE))) stop("reader exited early")
    }
    for (i in 1:1024) {
        record <- make_record(i)
        if (i %% 64L == 0L) invisible(gc(full = i %% 256L == 0L))
    }
    record <- make_record(1025L)
    answers <- lapply(jobs, wait)
    rm(record)
    invisible(gc())
    for (k in seq_along(jobs)) {
        x <- answers[[k]]
        info <- thread_info(jobs[[k]])
        stopifnot(identical(x[[1L]], make_record(0L)),
                  identical(x[[2L]], make_record(1025L)),
                  info[["promoted"]] == 0L,
                  info[["lookups"]] >= x[[3L]] + 1L)
    }
    cat("Round", round, "total reads", sum(vapply(answers, `[[`, 0L, 3L)), "\n")
}
