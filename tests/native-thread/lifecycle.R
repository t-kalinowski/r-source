options(warn = 2, threads = 2L, threads.direct = FALSE)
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
              thread_info()$pinned_bytes == 8 * length(x), cancel(busy))
    expect_error(wait(busy), "cancelled")
    options(threads = 1L)
    stopifnot(identical(wait(background(7L)), 7L))
} else if (scenario == "cancellation") {
    # A completed task's input handler must not wait for unrelated work.
    slow <- background(repeat {})
    fast <- background(42L)
    cat("CANCEL_STAGE submitted\n")
    await(function() resolved(fast))
    Sys.sleep(0.05)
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
    local({
        parent <- background(repeat {})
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
} else if (scenario == "interrupt_select") {
    future <- background(repeat {})
    cat("SIGNAL_READY\n")
    caught <- tryCatch({ Sys.sleep(20); FALSE }, interrupt = function(e) TRUE)
    stopifnot(caught)
    cancel(future)
    expect_error(wait(future), "cancelled")
} else if (scenario == "live_select") {
    # Keep a reader running across the interrupt. The driver watches
    # the other future's descriptor, so no delay determines readiness.
    options(threads.direct = TRUE)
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
} else if (scenario %in% c("unwind_barrier", "unwind_inner")) {
    # Throw past the routine that borrowed x. Its error handler needs the
    # caller to finish a native write before it can resume.
    library(nativecompat)
    library(threadpolicy)
    invisible(native_hold)
    invisible(native_ready)
    invisible(native_apply)
    invisible(compiler::enableJIT(0))
    input <- file("stdin", open = "r")
    gate <- background(repeat {}, shared = FALSE)
    fd <- thread_event_fd(gate)
    x <- rep(5, 100000L)
    handler <- function(e) {
        while (!native_ready(fd)) {
            if (x[[1L]] != 5) stop("observed a native write")
        }
        x[[1L]]
    }
    invoke <- function(x) tryCatch(
        native_hold(x, function() stop("release")), error = handler)
    reader <- if (scenario == "unwind_barrier") background(invoke(x))
    else {
        invoke <- compiler::cmpfun(invoke)
        background(native_apply(invoke, x))
    }
    stopifnot(identical(readLines(input, n = 1L), "resume"))
    native_mutate(x, 9)
    stopifnot(!resolved(reader), cancel(gate), wait(reader) == 5, x[1L] == 9)
} else if (scenario %in% c("interrupt_barrier", "nested_barrier")) {
    # A registered routine holds a raw pointer while calling back into R.
    # The worker must not acknowledge detachment inside that nested call.
    library(nativecompat)
    invisible(native_hold)
    input <- file("stdin", open = "r")
    x <- rep(1, 1000L)
    future <- if (scenario == "interrupt_barrier")
        background(native_hold(x, function() repeat {}))
    else
        background(native_hold(x, function() {
            tryCatch(stop("stay inside"), error = function(e) repeat {})
        }))
    stopifnot(thread_info(future)[["input_shared_bytes"]] == 8000)
    stopifnot(identical(readLines(input, n = 1L), "resume"))
    cat("SIGNAL_READY\n")
    caught <- tryCatch({
        # .C enters the native barrier before resolving this missing symbol.
        try(.C("native_threads_intentionally_missing_symbol"), silent = TRUE)
        Sys.sleep(0.05)
        FALSE
    }, interrupt = function(e) TRUE)
    stopifnot(caught)
    await(function() resolved(future))
    expect_error(wait(future), "cancelled")
} else if (scenario == "notification") {
    fd <- thread_event_fd()
    future <- background({
        total <- 0
        for (i in seq_len(20000L)) total <- total + i
        total
    })
    cat("NOTIFICATION_FD=", fd, "\n", sep = "")
    # A blocking ordinary pipe read leaves the completion FD to the external
    # test driver. The driver observes readiness with select(), then resumes us.
    input <- file("stdin", open = "r")
    stopifnot(identical(readLines(input, n = 1L), "resume"))
    close(input)
    thread_poll()
    stopifnot(resolved(future), identical(wait(future), 200010000))
} else if (scenario == "fork") {
    future <- background(42L)
    stopifnot(identical(wait(future), 42L))
    child <- parallel::mcparallel({
        info <- tryCatch(thread_info(), error = conditionMessage)
        result <- tryCatch(wait(future), error = conditionMessage)
        rm(future)
        gc()
        c(info, result)
    }, silent = TRUE)
    answer <- parallel::mccollect(child)[[1L]]
    stopifnot(is.character(answer), length(answer) == 2L,
              all(grepl("after fork", answer, fixed = TRUE)),
              identical(wait(background(21L * 2L)), 42L))
} else stop("unknown lifecycle scenario: ", scenario)

cat("PASS ", scenario, "\n", sep = "")
