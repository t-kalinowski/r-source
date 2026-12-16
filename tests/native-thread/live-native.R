library(threadpolicy)
options(threads = 1L, warn = 2)

first <- function(x) x[[1L]]
# The first submission can happen inside a callback, before there is a
# pool to park. Neither an inner return nor GC can release the outer pause.
x <- rep(1.5, 8192L)
held <- native_callback(function() {
    f <- native_callback(function() background(first, x))
    g <- then(f, function(value) value + 1)
    invisible(gc())
    stopifnot(thread_status(f) == "queued", thread_status(g) == "queued")
    problem <- tryCatch(wait(g), error = identity)
    stopifnot(inherits(problem, "error"),
              grepl("native callback", conditionMessage(problem), fixed = TRUE))
    native_mutate(x, 41)
    stopifnot(thread_status(f) == "queued")
    g
})
stopifnot(identical(wait(held), 42), thread_info(held)[["direct"]] == 1)

# A non-local exit also releases jobs created by this callback.
escaped <- NULL
problem <- tryCatch(native_callback(function() {
    escaped <<- background(first, x)
    stop("leave callback")
}), error = identity)
stopifnot(identical(conditionMessage(problem), "leave callback"),
          identical(wait(escaped), 41))

# A native callback can keep writable pointers across re-entry into R.
# Waiting for work paused by such a callback must signal a condition.
spin <- function(x) repeat { sum(x) }
for (which_wait in list(wait, function(f) wait_any(list(f)))) {
    x <- rep(1.5, 8192L)
    busy <- background(spin, x)
    while (thread_status(busy) == "queued") {}
    reader <- background(first, x)
    problem <- tryCatch(native_callback(function() {
        native_callback(function() {
            native_mutate(x, 3)
            invisible(gc())
        })
        stopifnot(cancel(busy))
        which_wait(reader)
    }), error = identity)
    stopifnot(inherits(problem, "error"),
              grepl("native callback", conditionMessage(problem), fixed = TRUE))
    stopifnot(identical(wait(reader), 3),
              inherits(tryCatch(wait(busy), error = identity), "thread_cancelled"))
}

# A non-local exit releases the outer native scope as well.
busy <- background(spin, x)
while (thread_status(busy) == "queued") {}
failed <- tryCatch(native_callback(function() stop("outer")), error = identity)
stopifnot(conditionMessage(failed) == "outer", cancel(busy))
stopifnot(identical(wait(background(first, x)), 3))
cat("Native entry, reentrant waits and unwinding passed\n")
