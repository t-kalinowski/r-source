library(threadpolicy)
options(threads = 1L, warn = 2)

# A native callback can keep writable pointers across re-entry into R.
# Waiting for work paused by such a callback must signal a condition.
spin <- function(x) repeat { sum(x) }
first <- function(x) x[[1L]]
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
