options(threads = 1L, warn = 2)
echo <- function(x) x

# The result can close a cycle through its future. Keep the result
# while the caller holds the future, then collect the whole cycle.
cycle <- function() {
    value <- new.env(parent = emptyenv())
    value$job <- background(echo, value)
    stopifnot(identical(wait(value$job), value))
    value$job
}
held <- cycle()
invisible(gc())
thread_poll()
stopifnot(identical(wait(held)$job, held), thread_info()$live_tasks == 1L)
rm(held)
invisible(gc())
thread_poll()
stopifnot(thread_info()$live_tasks == 0L)

e <- new.env(parent = emptyenv())
e$n <- 7L
first <- background(echo, e)
stopifnot(identical(wait(first), e))

# A continuation can be queued after publication. The parent may then
# lose its last handle before the child has entered the evaluator.
# At width one the blocker is ahead of the child in the FIFO. A
# status request parks it while the session is busy.
parent <- background({ value <- new.env(parent = emptyenv()); value$n <- 42L; value })
invisible(wait(parent))
spin <- function() repeat { resolved(first) }
blocker <- background(spin)
next_job <- then(parent, function(value) value$n)
rm(parent)
invisible(gc())
thread_poll()
stopifnot(thread_status(next_job) == "queued", cancel(blocker),
          identical(wait(next_job), 42L))

second <- then(first, echo)
stopifnot(identical(wait(second), e), thread_info(second)[["adopted_bytes"]] == 0)

# A dynamic reference reads the published value. A status
# query must observe the task at the call site, even behind a branch.
inspect <- function(f) list(resolved(f), thread_status(f), wait(f), wait(f))
reader <- background(inspect, first)
stopifnot(identical(wait(reader), list(TRUE, "succeeded", e, e)))
quiet <- background(invisible, 9L)
stopifnot(identical(wait(quiet), 9L))
read <- function(f) wait(f)
stopifnot(identical(withVisible(wait(background(read, quiet))),
                    withVisible(invisible(9L))))

# Register a chain and two siblings before the producer runs. Only
# the leaves remain reachable from R while the scheduler holds the edges.
gate <- background(spin)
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

# With one worker, a dynamic wait for a queued successor would deadlock.
# No scheduling dependency is exposed by an untaken branch.
gate <- background(spin)
maybe <- function(take) {
    if (take) wait(later_job)
    else list(resolved(later_job), thread_status(later_job))
}
status <- background(maybe, FALSE)
blocked <- background(maybe, TRUE)
later_job <- background(echo, 42L)
stopifnot(thread_status(status) == "queued", cancel(gate),
          identical(wait(status), list(FALSE, "queued")))
err <- tryCatch(wait(blocked), error = identity)
stopifnot(inherits(err, "thread_error"),
          grepl("unresolved", conditionMessage(err), fixed = TRUE),
          identical(wait(later_job), 42L))
err <- tryCatch(wait(background(read, gate)), error = identity)
stopifnot(inherits(err, "thread_error"),
          grepl("cancelled", conditionMessage(err), fixed = TRUE))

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
          identical(conditionMessage(err),
                    tryCatch(.Call(15L), error = conditionMessage)),
          thread_info(unsafe)[["native_calls"]] == 0)

# Propagate a failure down a chain without launching another evaluator.
bad <- function() stop("upstream failure")
failed <- then(then(background(bad), echo), echo)
err <- tryCatch(wait(failed), error = identity)
stopifnot(inherits(err, "thread_dependency_error"),
          grepl("upstream failure", conditionMessage(err), fixed = TRUE))
err <- tryCatch(wait(background(read, failed)), error = identity)
stopifnot(inherits(err, "thread_error"),
          grepl("upstream failure", conditionMessage(err), fixed = TRUE))
rm(list = ls())
invisible(gc())
thread_poll()
stopifnot(thread_info()$live_tasks == 0L)
cat("Direct continuations, identity, errors and cancellation passed\n")
