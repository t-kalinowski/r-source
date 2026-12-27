options(warn = 2L)
invisible(compiler::enableJIT(0L))
library(threadpolicy)
library(nativecompat)

child <- function(i, gate, mode) {
    previous <- gctorture2(7L)
    x <- rep.int(3L * i, 4096L)
    invisible(gc())
    gate$active <- TRUE
    while (is.null(gate$release)) {}
    if (mode == "native") {
        x <- native_apply(function(value) { invisible(gc()); value }, x)
    } else if (mode == "host") {
        x <- native_callback(function() { invisible(gc()); x })
    } else if (mode == "promote") {
        invisible(parse(text = "42L"))
        invisible(gc())
    }
    list(x, previous)
}

parent <- function(i, gate, mode, pool) {
    previous <- gctorture2(11L)
    keep <- rep.int(i, 8192L)
    gate$ready <- TRUE
    while (is.null(pool$submit)) {}
    job <- background(child, i, gate, mode)
    gate$job <- job
    while (is.null(pool$start)) {}
    value <- wait(job)
    restored <- gctorture2(0L)
    invisible(gc())
    list(value, keep, previous, restored)
}

run <- function(width, f, mode) {
    options(threads = width)
    slots <- seq_len(width)
    pool <- new.env(parent = emptyenv())
    gates <- lapply(slots, function(i) new.env(parent = emptyenv()))
    jobs <- lapply(slots, function(i) background(f, i, gates[[i]], mode, pool))

    # Occupy every slot before any parent submits a child. A worker can
    # now make progress only by running its own child in the same slot.
    for (i in slots) {
        while (is.null(gates[[i]]$ready) && !resolved(jobs[[i]])) thread_poll()
        if (resolved(jobs[[i]])) stop(wait(jobs[[i]]))
    }
    pool$submit <- TRUE
    for (i in slots) {
        while (is.null(gates[[i]]$job) && !resolved(jobs[[i]])) thread_poll()
        if (resolved(jobs[[i]])) stop(wait(jobs[[i]]))
        stopifnot(thread_status(gates[[i]]$job) == "queued")
    }
    # A collection can stop several parents as they release their slots.
    # Each requested child is already eligible when its parent waits.
    pool$start <- TRUE
    invisible(gc(full = FALSE))
    for (i in slots) {
        while (is.null(gates[[i]]$active) && !resolved(jobs[[i]])) thread_poll()
        if (resolved(jobs[[i]])) stop(wait(jobs[[i]]))
        info <- thread_info(jobs[[i]])
        stopifnot(info[["waiting"]] == 1, !resolved(gates[[i]]$job),
                  info[["worker"]] == thread_info(gates[[i]]$job)[["worker"]])
    }

    # Trace both sets of live vectors before allowing any child to exit.
    invisible(gc(full = FALSE))
    invisible(gc())
    for (gate in rev(gates)) gate$release <- TRUE
    for (i in rev(slots)) {
        result <- wait(jobs[[i]])
        expected <- list(rep.int(3L * i, 4096L), 0L)
        info <- thread_info(gates[[i]]$job)
        stopifnot(identical(result, list(expected, rep.int(i, 8192L), 0L, 11L)),
                  identical(wait(gates[[i]]$job), expected),
                  thread_info(jobs[[i]])[["promoted"]] == 0,
                  info[["promoted"]] == as.integer(mode == "promote"),
                  info[["host_calls"]] == as.integer(mode == "host"))
    }
}
modes <- c("private", "native", "host", "promote")
requested <- commandArgs(TRUE)
if (length(requested)) {
    stopifnot(length(requested) == 1L, requested %in% modes)
    modes <- requested
}
for (mode in modes) {
    for (f in list(parent, compiler::cmpfun(parent))) {
        for (width in c(1L, 2L, 4L, 8L)) {
            run(width, f, mode)
            invisible(gc())
            thread_poll()
            stopifnot(thread_info()$pending == 0L, thread_info()$live_tasks == 0L)
        }
    }
}
cat("Collection with every worker running its own child passed\n")
