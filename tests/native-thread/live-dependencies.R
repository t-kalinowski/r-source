options(threads = 1L, warn = 2)
echo <- function(x) x
e <- new.env(parent = emptyenv())
e$n <- 7L
first <- background(echo, e)
stopifnot(identical(wait(first), e))
second <- then(first, echo)
stopifnot(identical(wait(second), e), thread_info(second)[["direct"]] == 1,
          thread_info(second)[["adopted_bytes"]] == 0)

# Register a chain and two siblings before the producer runs. Only
# the leaves remain reachable from R while the scheduler holds the edges.
spin <- function() repeat {}
gate <- background(spin)
while (thread_status(gate) == "queued") {}
make <- function(x) function() x
producer <- background(make, e)
child <- then(producer, function(f) f())
offset <- 1L
left <- then(child, function(x, extra) x$n + extra + late, extra = offset)
right <- then(child, echo)
gone <- then(child, echo)
stopifnot(cancel(gone), thread_status(left) == "queued")
late <- 2L
offset <- -100L
rm(producer, child)
invisible(gc())
stopifnot(cancel(gate), identical(wait(left), 10L), identical(wait(right), e),
          inherits(tryCatch(wait(gone), error = identity), "thread_cancelled"))

# Preserve values that look like expressions and valid NULL results.
for (x in list(NULL, quote(unknown), quote(stop("data"))))
    stopifnot(identical(wait(then(background(echo, x), echo)), x))

# An ordinary builtin sees the same evaluated argument list as a closure.
total <- background(sum, 1:5, NA_integer_, na.rm = TRUE)
stopifnot(identical(wait(then(total, `+`, 2L)), 17L),
          identical(wait(then(total, list, label = quote(missing_name))),
                    list(15L, label = quote(missing_name))),
          identical(withVisible(wait(then(total, invisible))), withVisible(invisible(15L))))
unsafe <- then(total, .Call)
err <- tryCatch(wait(unsafe), error = identity)
stopifnot(inherits(err, "thread_error"),
          grepl("'.Call' is not supported", conditionMessage(err), fixed = TRUE))

# Propagate a failure down a chain without launching another evaluator.
bad <- function() stop("upstream failure")
failed <- then(then(background(bad), echo), echo)
err <- tryCatch(wait(failed), error = identity)
stopifnot(inherits(err, "thread_dependency_error"),
          grepl("upstream failure", conditionMessage(err), fixed = TRUE))
rm(list = ls())
invisible(gc())
thread_poll()
stopifnot(thread_info()$live_tasks == 0L)
cat("Direct continuations, identity, errors and cancellation passed\n")
