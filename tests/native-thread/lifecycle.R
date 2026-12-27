options(warn = 2, threads = 2L)
scenario <- commandArgs(trailingOnly = TRUE)[[1L]]

expect_error <- function(expr, text) {
    result <- tryCatch(expr, error = identity)
    stopifnot(inherits(result, "error"),
              grepl(text, conditionMessage(result), fixed = TRUE))
    invisible(result)
}

await <- function(test, timeout = 10) {
    until <- proc.time()[["elapsed"]] + timeout
    while (!test()) {
        stopifnot(proc.time()[["elapsed"]] < until)
        Sys.sleep(0.01)
    }
}

if (scenario == "environment") {
    before_env <- Sys.getenv()
    before_locale <- Sys.getlocale()
    stopifnot(identical(wait(background(42L)), 42L))
    after_env <- Sys.getenv()
    after_locale <- Sys.getlocale()
    if (!identical(before_env, after_env)) {
        changed <- union(names(before_env), names(after_env))
        changed <- changed[is.na(match(changed, names(before_env))) |
                           is.na(match(changed, names(after_env))) |
                           before_env[changed] != after_env[changed]]
        stop("startup changed process environment: ", paste(changed, collapse = ", "))
    }
    stopifnot(identical(before_locale, after_locale))
} else if (scenario == "resize") {
    options(threads = 1L)
    x <- rep(1, 10000L)
    busy <- background({ sum(x); repeat {} })
    while (thread_status(busy) == "queued") {}
    options(threads = 2L)
    stopifnot(identical(wait(background(42L)), 42L),
              thread_status(busy) == "running", thread_info()$workers == 2L,
              cancel(busy))
    expect_error(wait(busy), "cancelled")
    options(threads = 1L)
    stopifnot(identical(wait(background(7L)), 7L))
} else if (scenario == "cancellation") {
    # A completed task's input handler must not wait for unrelated work.
    slow <- background(repeat {})
    fast <- background(42L)
    cat("CANCEL_STAGE submitted\n")
    await(function() resolved(fast))
    stopifnot(!resolved(slow), identical(wait(fast), 42L), cancel(slow))
    expect_error(wait(slow), "cancelled")
    cat("CANCEL_STAGE first_cancelled\n")
    stopifnot(identical(thread_status(slow), "cancelled"), !cancel(slow))

    # Scheduler dependencies do not occupy a worker while awaiting a parent.
    options(threads = 1L)
    f <- background(10L)
    g <- then(f, function(x) x + 1L)
    h <- then(g, function(x) x + 1L)
    stopifnot(identical(wait(h), 12L))
    cat("CANCEL_STAGE chain_completed\n")
    failed <- then(background(stop("lifecycle parent failure")), identity)
    expect_error(wait(failed), "dependency failed")
    cat("CANCEL_STAGE failure_propagated\n")

    # Last-dependent release must cancel an otherwise unreachable parent.
    options(threads = 2L)
    # The job must not retain the frame that owns both handles.
    spin <- function() repeat {}
    local({
        parent <- background(spin)
        child <- then(parent, identity)
        cancel(child)
    })
    cat("CANCEL_STAGE before_gc\n")
    gc()
    cat("CANCEL_STAGE dropped_handles\n")
    await(function() { thread_poll(); thread_info()$pending == 0L })
    stopifnot(identical(wait(background(6L * 7L)), 42L))
} else if (scenario == "shutdown") {
    future <- background(repeat {})
    cat("EXIT_READY\n")
    quit(save = "no", status = 0L, runLast = FALSE)
} else if (scenario == "live_shutdown") {
    library(threadpolicy)
    options(threads = 3L)
    spin <- function() repeat {}
    future <- background(spin)
    while (thread_status(future) == "queued") {}
    reader <- background(function(f) wait(f), future)
    while (!resolved(reader) && !thread_info(reader)[["waiting"]]) thread_poll()
    stopifnot(thread_info(reader)[["waiting"]] == 1)
    selector <- background(function(f) wait_any(f), list(reader, future))
    while (!resolved(selector) && !thread_info(selector)[["waiting"]]) thread_poll()
    stopifnot(thread_info(selector)[["waiting"]] == 1)
    native_callback(function() {
        cat("PASS live_shutdown\n")
        quit(save = "no", status = 0L, runLast = FALSE)
    })
} else if (scenario %in% c("promoted_shutdown", "host_shutdown", "host_promoted_shutdown")) {
    # The session evaluates y with the requesting worker still parked.
    # A host callback also borrows the worker's interpreter.
    library(threadpolicy)
    read <- switch(scenario,
        promoted_shutdown = function(i, y) { invisible(parse(text = "1L")); y },
        host_shutdown = function(i, y) native_callback(function() y),
        host_promoted_shutdown = function(i, y) native_callback(function() {
            invisible(parse(text = "1L"))
            force(y)
        }))
    mtlapply(1L, read, y = {
        cat("PASS ", scenario, "\n", sep = "")
        quit(save = "no", status = 0L, runLast = FALSE)
    })
    stop("map returned after quit()")
} else if (scenario == "interrupt_select") {
    future <- background(repeat {})
    caught <- tryCatch({
        cat("SIGNAL_READY\n")
        Sys.sleep(Inf)
        FALSE
    }, interrupt = function(e) TRUE)
    stopifnot(caught)
    cancel(future)
    expect_error(wait(future), "cancelled")
} else if (scenario == "live_select") {
    # Keep a reader running across the interrupt. The driver watches
    # the other future's descriptor, so no delay determines readiness.
    released <- FALSE
    weight <- 2
    read_twice <- function() {
        saved <- weight
        while (!released) {}
        list(saved, weight)
    }
    reader <- background(read_twice)
    while (!resolved(reader) && thread_info(reader)[["lookups"]] < 4) thread_poll()
    stopifnot(!resolved(reader))
    calculate <- function(n) {
        total <- 0
        for (i in seq_len(n)) total <- total + weight
        total
    }
    job <- background(calculate, 4096L)
    caught <- tryCatch({
        cat("COMPLETION_FD=", thread_event_fd(job), "\n", sep = "")
        Sys.sleep(Inf)
        FALSE
    }, interrupt = function(e) TRUE)
    stopifnot(caught, resolved(job), identical(wait(job), 8192))
    info <- thread_info(job)
    stopifnot(info[["session_requests"]] < info[["lookups"]])
    weight <- list(3L)
    invisible(gc())
    released <- TRUE
    stopifnot(identical(wait(reader), list(2, weight)))
} else if (scenario == "argument_select") {
    # Let the registered pool handler serve the child's argument while
    # the serial caller sleeps. The driver interrupts only on completion.
    options(threads = 1L)
    answer <- mtlapply(1L, function(i, y) {
        child <- background(y)
        caught <- tryCatch({
            cat("COMPLETION_FD=", thread_event_fd(child), "\n", sep = "")
            Sys.sleep(Inf)
            FALSE
        }, interrupt = function(e) TRUE)
        stopifnot(caught, resolved(child))
        wait(child)
    }, y = wait(background(47L)))
    stopifnot(identical(answer, list(47L)))
} else if (scenario == "interrupt_wait") {
    # The first completion proves that the wait inside the callback
    # admitted readers. The interrupt handler runs in that same callback.
    library(nativecompat)
    library(threadpolicy)
    x <- rep(5, 100000L)
    later <- NULL
    value <- native_hold(x, function() {
        busy <- background(repeat {})
        ready <- background(42L)
        cat("COMPLETION_FD=", thread_event_fd(ready), "\n", sep = "")
        tryCatch(wait(busy), interrupt = function(e) {
            stopifnot(identical(wait(ready), 42L), cancel(busy))
            later <<- background(function(x) x[[1L]], x)
            native_mutate(x, 9)
            stopifnot(thread_status(later) == "queued")
        })
    })
    stopifnot(identical(value, 9), identical(wait(later), 9))
} else if (scenario %in% c("interrupt_callback", "interrupt_nested")) {
    # A stock extension can hold a pointer across re-entry into R. Unwinding
    # the callback on SIGINT must release its pause, including nested calls.
    library(nativecompat)
    library(threadpolicy)
    x <- rep(5, 100000L)
    future <- NULL
    hold <- function() {
        future <<- background(function(x) x[[1L]], x)
        stopifnot(thread_status(future) == "queued")
        native_mutate(x, 9)
        cat("SIGNAL_READY\n")
        repeat {}
    }
    callback <- if (scenario == "interrupt_nested")
        function() native_callback(hold)
    else hold
    caught <- tryCatch({
        native_hold(x, callback)
        FALSE
    }, interrupt = function(e) TRUE)
    stopifnot(caught, identical(wait(future), 9), x[[1L]] == 9)
} else if (scenario == "notification") {
    # A constant expression can finish without a session lookup.
    fd <- thread_event_fd()
    future <- background(42L)
    cat("NOTIFICATION_FD=", fd, "\n", sep = "")
    # A blocking ordinary pipe read leaves the completion FD to the external
    # test driver. The driver observes readiness with select(), then resumes us.
    input <- file("stdin", open = "r")
    stopifnot(identical(readLines(input, n = 1L), "resume"))
    close(input)
    thread_poll()
    stopifnot(resolved(future), identical(wait(future), 42L))
} else if (scenario %in% c("vector_limit", "node_limit")) {
    # Queue the continuation before the oversized answer can be published.
    options(threads = 1L)
    block <- background(repeat {})
    while (thread_status(block) == "queued") {}
    if (scenario == "vector_limit") {
        per_mb <- 1048576 / 8
        limit <- ceiling(gc()["Vcells", "gc trigger"] / per_mb)
        stopifnot(mem.maxVSize(limit) == limit)
        # The result fits alone. Even after collecting the dead allocation,
        # keeping the other live vector puts the session over the limit.
        keep <- numeric(16 * per_mb)
        dead <- numeric(24 * per_mb)
        rm(dead)
        build <- numeric
        n <- as.integer((limit - 8) * per_mb)
        text <- "mem.maxVSize()"
    } else {
        limit <- gc()["Ncells", "gc trigger"]
        stopifnot(mem.maxNSize(limit) == limit)
        n <- as.integer(limit + 10000L)
        build <- function(n) {
            x <- NULL
            for (i in seq_len(n)) x <- list(x)
            x
        }
        text <- "mem.maxNSize()"
    }
    job <- background(build, n)
    child <- then(job, identity)
    other <- background(42L)
    first <- expect_error({
        stopifnot(cancel(block))
        wait(job)
    }, text)
    stopifnot(inherits(first, "thread_error"), thread_status(job) == "failed",
              inherits(expect_error(wait(child), text), "thread_dependency_error"),
              identical(wait(other), 42L), identical(wait(background(6L * 7L)), 42L))
    if (scenario == "vector_limit") {
        stopifnot(keep[[1L]] == 0, gc()["Vcells", "gc trigger"] <= limit * per_mb)
        # This time only the queued call needs the 16 MiB input. Once the
        # worker finishes, the replacement vector fits without it.
        block <- background(repeat {})
        while (thread_status(block) == "queued") {}
        keep[[1L]] <- 42
        size <- as.integer((limit + 8) * per_mb - gc()["Vcells", "used"])
        replace <- background(rep_len, keep, size)
        rm(keep)
        invisible(gc())
        stopifnot(cancel(block))
        value <- wait(replace)
        stopifnot(length(value) == size, value[[1L]] == 42)
        rm(value, replace)
        invisible(gc())
        n <- as.integer((limit + 8) * per_mb)
        expect_error(wait(background(build, n)), text)
    }
    options(threads = 2L)
    invisible(gc())
    expect_error(mtlapply(n, build), text)
    if (scenario == "vector_limit")
        stopifnot(numeric(8 * per_mb)[[1L]] == 0,
                  gc()["Vcells", "gc trigger"] <= limit * per_mb)
    stopifnot(identical(mtlapply(1:2, identity), list(1L, 2L)))
    cat("Recovered from ", scenario, "\n", sep = "")
    wait(job)
    stop("second wait returned an oversized result")
} else if (scenario == "gc_inhibited") {
    library(threadpolicy)
    options(threads = 1L)
    fd <- thread_event_fd()
    thread_poll()
    future <- NULL
    # ALTREP element callbacks temporarily inhibit collection. Keep an
    # allocation beyond the shared trigger alive while publishing a job.
    cells <- as.integer(gc()["Vcells", "gc trigger"] + 1048576L)
    strings <- native_lazy_strings(1L, function(i) {
        keep <- numeric(cells)
        native_idle(fd, function() {
            future <<- background(function(x) x, 42L)
        }, function() {
            thread_poll()
            resolved(future)
        })
        stopifnot(length(keep) == cells)
        "done"
    })
    stopifnot(identical(strings[[1L]], "done"), identical(wait(future), 42L))
    thread_poll()
} else if (scenario == "fork") {
    # Changing the width before the first job leaves both processes
    # free to start their own pools.
    stopifnot(thread_info()$workers == 0L)
    first <- parallel::mcparallel(wait(background(6L * 7L)), silent = TRUE)
    stopifnot(identical(parallel::mccollect(first)[[1L]], 42L),
              thread_info()$workers == 0L)
    future <- background(42L)
    stopifnot(identical(wait(future), 42L))
    fd <- file.path("/proc/self/fd", thread_event_fd(future))
    # Both ends name the same pipe. A child can reuse descriptor numbers.
    pool <- Sys.readlink(file.path("/proc/self/fd", thread_event_fd()))
    pool_ends <- function() {
        paths <- list.files("/proc/self/fd", full.names = TRUE)
        paths[which(Sys.readlink(paths) == pool)]
    }
    ends <- pool_ends()
    stopifnot(startsWith(pool, "pipe:["), length(ends) == 2L)
    child <- parallel::mcparallel({
        stopifnot(!length(pool_ends()))
        expect_error(background(1L), "after fork")
        info <- tryCatch(thread_info(), error = conditionMessage)
        result <- tryCatch(wait(future), error = conditionMessage)
        stopifnot(file.exists(fd))
        rm(future)
        gc()
        stopifnot(!file.exists(fd))
        c(info, result)
    }, silent = TRUE)
    answer <- parallel::mccollect(child)[[1L]]
    stopifnot(is.character(answer), length(answer) == 2L,
              all(grepl("after fork", answer, fixed = TRUE)),
              identical(pool_ends(), ends), file.exists(fd),
              identical(wait(future), 42L),
              identical(wait(background(21L * 2L)), 42L))

    # Only the parent has a worker holding the LAPACK module.
    gate <- FALSE
    job <- background({
        value <- solve(diag(2L))
        while (!gate) {}
        value
    })
    while (!resolved(job) && !thread_info(job)[["native_calls"]]) thread_poll()
    if (resolved(job)) wait(job)
    path <- getLoadedDLLs()[["lapack"]][["path"]]
    child <- parallel::mcparallel({
        stopifnot(!length(pool_ends()))
        expect_error(cancel(job), "after fork")
        dyn.unload(path)
        options(threads = 1L)
        stopifnot(identical(mtlapply(1:2, function(i, x) i + x, x = 40L),
                            list(41L, 42L)))
        !"lapack" %in% names(getLoadedDLLs())
    }, silent = TRUE)
    answer <- parallel::mccollect(child)[[1L]]
    expect_error(dyn.unload(path), "in use by a worker")
    gate <- TRUE
    stopifnot(identical(wait(job), diag(2L)), identical(answer, TRUE),
              identical(pool_ends(), ends))
} else stop("unknown lifecycle scenario: ", scenario)

cat("PASS ", scenario, "\n", sep = "")
