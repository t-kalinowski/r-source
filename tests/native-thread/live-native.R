library(threadpolicy)
library(nativecompat)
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
    stopifnot(identical(wait(g), 2.5))
    later <- background(first, x)
    native_mutate(x, 41)
    stopifnot(thread_status(later) == "queued")
    later
})
stopifnot(identical(wait(held), 41))

# A non-local exit also releases jobs created by this callback.
escaped <- NULL
problem <- tryCatch(native_callback(function() {
    escaped <<- background(first, x)
    stop("leave callback")
}), error = identity)
stopifnot(identical(conditionMessage(problem), "leave callback"),
          identical(wait(escaped), 41))

# Each wait may run workers while a native pointer is on the stack.
# Restore the enclosing pause before re-entering any callback.
spin <- function(x) repeat { sum(x) }
for (which_wait in list(wait, function(f) {
    stopifnot(wait_any(list(f)) == 1L)
    wait(f)
})) {
    x <- rep(1.5, 8192L)
    busy <- background(spin, x)
    while (thread_status(busy) == "queued") {}
    reader <- background(first, x)
    value <- native_hold(x, function() {
        native_callback(function() {
            native_mutate(x, 3)
            invisible(gc())
            stopifnot(cancel(busy), identical(which_wait(reader), 3))
        })
        later <- background(first, x)
        native_mutate(x, 4)
        stopifnot(thread_status(later) == "queued", identical(wait(later), 4))
    })
    stopifnot(identical(value, 4), identical(wait(reader), 3),
              inherits(tryCatch(wait(busy), error = identity), "thread_cancelled"))
}

options(threads = 3L)
counts <- 0L
add <- function(i, delta) i + delta
mapped <- native_callback(function() {
    answers <- mtlapply(1:11, add, { counts <<- counts + 1L; x[[1L]] })
    f <- background(first, x)
    stopifnot(thread_status(f) == "queued")
    list(answers, f)
})
stopifnot(counts == 1L, identical(mapped[[1L]], as.list(1:11 + 4)),
          identical(wait(mapped[[2L]]), 4))

# A non-local exit releases the outer native scope as well.
busy <- background(spin, x)
while (thread_status(busy) == "queued") {}
failed <- tryCatch(native_callback(function() stop("outer")), error = identity)
stopifnot(conditionMessage(failed) == "outer", cancel(busy))
stopifnot(identical(wait(background(first, x)), 4))
cat("Native entry, reentrant waits and unwinding passed\n")
