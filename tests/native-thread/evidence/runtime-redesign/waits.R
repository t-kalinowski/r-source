# Run in a fresh process. Keep 12 jobs in each of nine layers parked
# on a single producer until every wait and cancellation is observable.
options(warn = 2L)
invisible(compiler::enableJIT(0L))

worker <- function(job) thread_info(job)[["worker"]]
parked <- function(job) {
    while (!thread_info(job)[["waiting"]]) {
        stopifnot(!resolved(job))
        thread_poll()
    }
    worker(job)
}

combine <- function(left, right, i) {
    saved <- list(i, rep.int(-i, 257L))
    first <- wait_any(list(right, left, right, left))
    value <- wait(left) + wait(right) + i
    # Once both are done the earlier completion must still win.
    if (identical(left, right)) stopifnot(first == 1)
    stopifnot(identical(first, wait_any(list(right, left))),
              identical(saved, list(i, rep.int(-i, 257L))))
    value
}

columns <- 1:12
for (fun in list(combine, compiler::cmpfun(combine))) {
    options(threads = 1L)
    gate <- new.env(parent = emptyenv())
    root <- background({
        gate$started <- TRUE
        while (is.null(gate$go)) {}
        1L
    })
    while (is.null(gate$started) && !resolved(root)) thread_poll()
    stopifnot(!resolved(root))

    # Each job reads two columns from the preceding layer. At width
    # two the producer leaves just one worker to park the entire layer.
    prior <- rep(list(root), length(columns))
    expected <- rep(1L, length(columns))
    jobs <- list()
    workers <- numeric()
    values <- integer()
    for (j in 1:9) {
        options(threads = if (j %% 2L) 8L else 2L)
        offset <- 1L + (columns + j) %% length(columns)
        layer <- lapply(columns, function(i)
            background(fun, prior[[i]], prior[[offset[i]]], i))
        workers <- c(workers, vapply(layer, parked, 0))
        jobs <- c(jobs, layer)
        prior <- layer
        expected <- expected + expected[offset] + columns
        values <- c(values, expected)
        if (j %% 2L == 0L) invisible(gc(full = j %% 4L == 0L))
    }

    # Cancel only the extra readers. The sole slot must serve their
    # unwinds even though the producer is still running.
    options(threads = 2L)
    extra <- lapply(prior, function(job) background(fun, job, root, 3L))
    invisible(vapply(extra, parked, 0))
    options(threads = 1L)
    stopifnot(all(vapply(extra, cancel, FALSE)))
    for (job in extra) {
        result <- tryCatch(wait(job), error = identity)
        stopifnot(inherits(result, "thread_cancelled"))
    }
    invisible(gc())
    stopifnot(!resolved(root), !any(vapply(jobs, resolved, FALSE)))

    gate$go <- TRUE
    observed <- rev(vapply(rev(jobs), wait, 1L))
    stopifnot(identical(observed, values), identical(wait(root), 1L),
              identical(workers, vapply(jobs, worker, 0)))
    options(threads = 8L)
    stopifnot(identical(mtlapply(columns, identity), as.list(columns)))
    cat(length(jobs), "jobs on", length(unique(workers)),
        "workers retained their values and worker numbers\n")
}
