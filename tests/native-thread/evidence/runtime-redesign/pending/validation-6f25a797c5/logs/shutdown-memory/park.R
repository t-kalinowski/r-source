options(threads = 2L, warn = 2L)
invisible(compiler::enableJIT(0L))
set.seed(1L)
exercise <- function() {
    gate <- new.env(parent = emptyenv())
    producer <- background({
        gate$open <- TRUE
        while (is.null(gate$done)) {}
        42L
    })
    while (is.null(gate$open) && !resolved(producer)) thread_poll()
    stopifnot(!resolved(producer))
    a <- background(wait(producer))
    while (!resolved(a) && !thread_info(a)[["waiting"]]) thread_poll()
    b <- background(wait_any(list(producer, producer)))
    while (!resolved(b) && !thread_info(b)[["waiting"]]) thread_poll()
    stopifnot(!resolved(a), !resolved(b))
    origin <- thread_info(b)[["worker"]]
    stopifnot(thread_info(a)[["worker"]] == origin,
              thread_info(producer)[["worker"]] != origin)
    options(threads = 1L)
    invisible(gc(full = TRUE))
    stopifnot(cancel(a))
    gate$done <- TRUE
    stopifnot(inherits(tryCatch(wait(a), error = identity), "thread_cancelled"),
              identical(wait(b), 1), identical(wait(producer), 42L),
              thread_info(b)[["worker"]] == origin)
    options(threads = 2L)
    stopifnot(identical(wait(background(17L)), 17L))
}
exercise()
invisible(gc(full = TRUE))
thread_poll()
stopifnot(thread_info()$pending == 0L, thread_info()$live_tasks == 0L)
cat("Parked waits, collection, width drop, cancellation, reuse passed\n")
