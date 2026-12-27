# Run with --max-ppsize. The fixture uses the installed PROTECT
# interface and keeps its entries live across an R callback.
options(threads = 1L, warn = 2)
library(nativecompat)
arg <- grep("^--max-ppsize=", commandArgs(), value = TRUE)
stopifnot(length(arg) == 1L)
limit <- as.integer(sub("^--max-ppsize=", "", arg))
fit <- (limit %/% 3L) * 2L
protect <- getDLLRegisteredRoutines("nativecompat")$.Call$native_protect
use <- function(n) .Call(protect, n, function() 42L)
overflow <- function(expr) tryCatch(expr, protectStackOverflowError = identity)
expected <- overflow(use(limit))
stopifnot(inherits(expected, "protectStackOverflowError"),
          identical(wait(background(overflow(use(limit)))), expected),
          identical(wait(background(use, fit)), 42L))

# Actual recursion on one native stack still trips its C stack check,
# independently of the configured protection and expression limits.
recurse <- getDLLRegisteredRoutines("nativecompat")$.Call$native_recurse
deep <- background(.Call(recurse, 100000L))
err <- tryCatch(wait(deep), CStackOverflowError = identity)
stopifnot(inherits(err, "CStackOverflowError"), inherits(err, "thread_error"),
          identical(wait(background(.Call(recurse, 16L))), 16L))

# Inspect the active stack from a native callback, its child and the
# resumed callback. Reading the bounds must leave the worker free to wait.
job <- background(.Call(protect, 1L, function() {
    before <- Cstack_info()
    child <- wait(background(Cstack_info()))
    after <- Cstack_info()
    list(before, child, after)
}))
snapshots <- wait(job)
for (info in snapshots)
    stopifnot(info[["current"]] > 0L, info[["current"]] < info[["size"]],
              info[["size"]] == snapshots[[1L]][["size"]])
stopifnot(snapshots[[1L]][["eval_depth"]] == snapshots[[3L]][["eval_depth"]],
          thread_info(job)[["exclusive"]] == 0)

# Each evaluation keeps its own last error across a wait on this worker.
remember <- function(message) {
    try(stop(message, call. = FALSE), silent = TRUE)
    geterrmessage()
}
outer <- remember("outer")
inner <- remember("inner")
job <- background({
    first <- remember("outer")
    second <- wait(background(remember, "inner"))
    list(first, second, geterrmessage())
})
stopifnot(identical(wait(job), list(outer, inner, outer)),
          identical(geterrmessage(), inner),
          identical(wait(background(geterrmessage())), ""))

# The caller and child each have a full protection stack. Together they
# exceed the limit. Collect with both stacks live, then overflow only the
# child's stack and resume the native callback on its original worker.
collect <- function(n) .Call(protect, n, function() {
    invisible(gc())
    42L
})
join <- function() .Call(protect, limit %/% 2L, function() {
    x <- rep.int(19L, 8192L)
    first <- background(collect, fit)
    y <- x[[1L]] + wait(first)
    second <- background(collect, fit)
    index <- wait_any(list(second, second))
    z <- wait(second)
    a <- overflow(wait(background(use, limit)))
    b <- overflow(wait(background(use, limit)))
    invisible(gc())
    list(first, second, y, x, index, z, a, b)
})
for (f in list(join, compiler::cmpfun(join))) {
    job <- background(f)
    result <- wait(job)
    worker <- thread_info(job)[["worker"]]
    stopifnot(thread_info()[["workers"]] == 1L,
              thread_info(result[[1L]])[["worker"]] == worker,
              thread_info(result[[2L]])[["worker"]] == worker,
              identical(result[[3L]], 61L),
              identical(result[[4L]], rep.int(19L, 8192L)),
              identical(result[[5L]], 1),
              identical(result[[6L]], 42L),
              inherits(result[[7L]], "protectStackOverflowError"),
              inherits(result[[7L]], "thread_error"),
              identical(result[[7L]], result[[8L]]),
              thread_info(job)[["exclusive"]] == 0,
              identical(wait(background(use, fit)), 42L))
}

# Cancel the child while its caller is waiting in a native callback.
# Unwind through that callback, catch the error in R and enter C again.
for (any in c(FALSE, TRUE)) {
    gate <- new.env(parent = emptyenv())
    job <- background({
        failed <- tryCatch(.Call(protect, fit, function() {
            gate$child <- background({
                gate$active <- TRUE
                repeat {}
            })
            if (any) wait_any(list(gate$child, gate$child))
            wait(gate$child)
        }), thread_cancelled = identity)
        list(failed, use(fit))
    })
    while (is.null(gate$active) && !resolved(job)) thread_poll()
    stopifnot(!resolved(job), thread_info(job)[["waiting"]] == 1)
    invisible(gc())
    stopifnot(cancel(gate$child))
    result <- wait(job)
    stopifnot(inherits(result[[1L]], "thread_cancelled"),
              identical(result[[2L]], 42L))
}

# The only worker starts the child while its caller waits. Cancelling
# a blocked continuation makes the caller ready during a native call.
# Poll for interrupts after unwinding a nested callback. The caller
# must resume only once the outer native frame returns or unwinds.
routines <- getDLLRegisteredRoutines("nativecompat")
probe <- function(gate, external, fail) {
    before <- function() {
        gate$active <- TRUE
        while (is.null(gate$poll)) {}
        tryCatch(.Call(protect, 1L, function() stop("inner")), error = identity)
    }
    after <- function() {
        gate$early <- !is.null(gate$resumed)
        if (fail) stop("outer")
        "returned"
    }
    answer <- tryCatch({
        if (external) .External(routines$.External$external_checkpoint, before, after)
        else .Call(routines$.Call$native_checkpoint, before, after)
    }, error = conditionMessage)
    while (is.null(gate$resumed)) {}
    answer
}
for (external in c(FALSE, TRUE)) for (fail in c(FALSE, TRUE)) {
    gate <- new.env(parent = emptyenv())
    job <- background({
        child <- background(probe, gate, external, fail)
        gate$other <- then(child, identity)
        index <- wait_any(list(child, gate$other))
        gate$resumed <- TRUE
        list(index, wait(child))
    })
    while (is.null(gate$active) && !resolved(job)) thread_poll()
    stopifnot(!resolved(job), thread_info(job)[["waiting"]] == 1,
              cancel(gate$other), wait_any(list(gate$other)) == 1)
    gate$poll <- TRUE
    expected <- if (fail) "outer" else "returned"
    stopifnot(identical(wait(job), list(2, expected)), identical(gate$early, FALSE))
}
# Native callbacks yield only at explicit waits. Keep the sole slot
# occupied after shrinking the pool so both children stay queued.
options(threads = 3L)
gate <- new.env(parent = emptyenv())
hold <- background(native_apply, function(gate) {
    gate$busy <- TRUE
    while (is.null(gate$release)) {}
    7L
}, gate)
first <- background(native_apply, function(gate) {
    gate$first <- TRUE
    while (is.null(gate$one)) {}
    wait(gate$x)
}, gate)
second <- background(native_apply, function(gate) {
    gate$second <- TRUE
    while (is.null(gate$two)) {}
    i <- wait_any(list(gate$y, gate$early, gate$early))
    list(i, thread_status(gate$x), thread_status(gate$y))
}, gate)
while (is.null(gate$busy) || is.null(gate$first) || is.null(gate$second)) {
    stopifnot(!resolved(hold), !resolved(first), !resolved(second))
    thread_poll()
}
options(threads = 1L)
gate$x <- background(42L)
gate$y <- background(43L)
gate$early <- then(second, identity)
gate$one <- TRUE
while (!thread_info(first)[["waiting"]] && !resolved(first)) thread_poll()
gate$two <- TRUE
while (!thread_info(second)[["waiting"]] && !resolved(second)) thread_poll()

# Cancelling a different target ends the second wait. Only x still
# has a waiter. It should start before the second caller resumes.
stopifnot(!resolved(first), !resolved(second), cancel(gate$early),
          thread_status(gate$early) == "cancelled",
          !thread_info(second)[["waiting"]], thread_status(gate$x) == "queued")
gate$release <- TRUE
observed <- wait(second)
stopifnot(wait(hold) == 7L, wait(first) == 42L, wait(gate$y) == 43L,
          identical(observed[[1L]], 2), observed[[2L]] != "queued",
          observed[[3L]] == "queued")

# One worker runs the producer, leaving one for the map. Two inputs can
# park inside C on that worker before the third releases the producer.
# The third must then yield to both callbacks before it can finish.
options(threads = 2L)
gate <- new.env(parent = emptyenv())
producer <- background({ while (is.null(gate$go)) {} ; 40L })
while (thread_status(producer) == "queued") thread_poll()
later <- then(producer, identity)
map <- function(i) {
    if (i == 3L) {
        invisible(gc())
        gate$go <- TRUE
        while (is.null(gate$first) || is.null(gate$second)) {}
        return(i)
    }
    .Call(protect, fit, function() {
        keep <- rep.int(i, 2048L)
        value <- wait(later)
        if (i == 1L) gate$first <- TRUE else gate$second <- TRUE
        keep[[2048L]] + value
    })
}
stopifnot(identical(mtlapply(1:3, map), list(41L, 42L, 3L)))
cat("Independent protection stacks, native callback waits and recovery passed\n")
