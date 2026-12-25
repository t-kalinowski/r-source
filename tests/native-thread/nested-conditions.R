options(threads = 1L, warn = 0L)
invisible(compiler::enableJIT(0L))

# A worker can recover from an inline failure, inspect the same
# condition again, and continue evaluating in its own interpreter.
recover <- function() {
    first <- background(stop("inner failure"))
    dependent <- then(first, identity)
    a <- tryCatch(wait(first), thread_error = identity)
    b <- tryCatch(wait(dependent), thread_dependency_error = identity)
    invisible(gc())
    list(a, b, tryCatch(wait(first), error = identity), wait(background(42L)), first)
}
for (fun in list(recover, compiler::cmpfun(recover))) {
    job <- background(fun)
    result <- wait(job)
    original <- tryCatch(wait(result[[5L]]), error = identity)
    stopifnot(inherits(original, "simpleError"), inherits(original, "thread_error"),
              identical(conditionMessage(original), "inner failure"),
              identical(result[[1L]], original), identical(result[[3L]], original),
              inherits(result[[2L]], "thread_dependency_error"),
              grepl("inner failure", conditionMessage(result[[2L]]), fixed = TRUE),
              identical(result[[4L]], 42L), thread_info(job)[["promoted"]] == 0)
}

# An uncaught error crosses several waits with its original call and
# a single thread_error class. A successful value can itself be an error.
failed <- background(stop("original"))
propagated <- background(wait(background(wait(failed))))
err <- tryCatch(wait(propagated), error = identity)
original <- tryCatch(wait(failed), error = identity)
stopifnot(identical(err, original), sum(class(err) == "thread_error") == 1L,
          identical(wait(background(wait(background(identity, original)))), original))

# Only a session wait consumes a warning. A worker handling a failure
# must leave the warning available to its caller.
warned <- background({ warning("before failure"); stop("after warning") })
reader <- background(tryCatch(wait(warned), thread_error = conditionMessage))
seen <- character()
observe <- function(job) withCallingHandlers(
    tryCatch(wait(job), thread_error = conditionMessage),
    warning = function(w) {
        seen <<- c(seen, conditionMessage(w))
        invokeRestart("muffleWarning")
    }
)
stopifnot(identical(observe(reader), "after warning"), !length(seen),
          identical(observe(warned), "after warning"),
          identical(observe(warned), "after warning"), identical(seen, "before failure"))

# Cancellation belongs to the producer. A reader can handle it and
# reuse the same slot even when the producer has already exited.
spin <- background(repeat {})
while (thread_status(spin) == "queued") thread_poll()
stopifnot(cancel(spin), wait_any(list(spin)) == 1)
reader <- background(tryCatch(wait(spin), thread_cancelled = function(e) 42L))
stopifnot(identical(wait(reader), 42L))

# A cancellation from the only worker must go through publication,
# including dependency failure, without evaluating the queued call.
gate <- new.env(parent = emptyenv())
job <- background({
    child <- background({ gate$ran <- TRUE })
    dependent <- then(child, identity)
    requested <- cancel(child)
    err <- tryCatch(wait(child), thread_cancelled = identity)
    dep <- tryCatch(wait(dependent), thread_dependency_error = identity)
    list(requested, err, dep, thread_status(child), cancel(child))
})
result <- wait(job)
stopifnot(isTRUE(result[[1L]]), inherits(result[[2L]], "thread_cancelled"),
          inherits(result[[3L]], "thread_dependency_error"),
          identical(result[[4L]], "cancelled"), identical(result[[5L]], FALSE),
          is.null(gate$ran), thread_info(job)[["exclusive"]] == 0)

# Cancelling a running peer wakes all waiters and notifies the session.
options(threads = 2L)
events <- thread_events()
spin <- background(repeat {})
while (thread_status(spin) == "queued") thread_poll()
events$add(spin)
job <- background({
    requested <- cancel(spin)
    list(requested, wait_any(list(spin)), resolved(spin), thread_status(spin))
})
stopifnot(identical(wait(job), list(TRUE, 1, TRUE, "cancelled")),
          identical(events$poll(), list(spin)), thread_info(job)[["exclusive"]] == 0)

# Input errors and a wait cycle can be caught without losing the caller.
gate <- new.env(parent = emptyenv())
gate$job <- background({
    while (is.null(gate$job)) {}
    handle <- function(e) conditionMessage(e)
    list(tryCatch(wait(gate$job), error = handle),
         tryCatch(wait(NULL), error = handle),
         tryCatch(wait_any(list(NULL)), error = handle),
         tryCatch(thread_status(NULL), error = handle),
         wait(background(42L)))
})
result <- wait(gate$job)
stopifnot(grepl("unresolved", result[[1L]]),
          identical(result[2:4], rep(list("expected a live native thread future"), 3L)),
          identical(result[[5L]], 42L))
cat("Worker handlers recover the published condition and preserve warnings\n")
