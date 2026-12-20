options(threads = 2L, warn = 2)
rejects <- function(f, reason) {
    message <- tryCatch(wait(f), thread_error = conditionMessage)
    stopifnot(is.character(message), grepl(reason, message, fixed = TRUE))
}

old <- getOption("digits")
bad <- function() .Internal(options(digits = -1L))
rejects(background(bad), "digits")
stopifnot(identical(getOption("digits"), old))

# Errors raised in a primitive itself must use the executing worker's
# escape context. A successful subsequent invocation restores visibility.
invalid <- function() invisible(1, 2)
rejects(background(invalid), "argument")
quiet <- function() invisible(5L)
stopifnot(identical(withVisible(wait(background(quiet))), withVisible(invisible(5L))))

forced <- FALSE
makeActiveBinding("active", function() forced <<- TRUE, globalenv())
touch <- function() active
rejects(background(touch), "active binding")
stopifnot(!forced)

spin <- function() repeat {}
loop <- background(spin)
while (thread_status(loop) == "queued") {}
stopifnot(cancel(loop))
rejects(loop, "cancelled")

add <- function(x) x + 1L
# Expressions resolve names when the worker evaluates them. A value
# supplied as an argument is selected at submission.
options(threads = 1L)
gate <- background(spin)
while (thread_status(gate) == "queued") {}
x <- 5L
eager <- background(add, x)
lexical <- background(add(x))
x <- 9L
stopifnot(cancel(gate), identical(wait(eager), 6L), identical(wait(lexical), 10L))

options(threads = 2L)
job <- background(add, 20L)
stopifnot(identical(wait(job), 21L))
stopifnot(identical(wait(then(job, add)), 22L),
          identical(wait(background(wait(job) * 2L)), 42L))

# Register a diamond before the producer has begun. No wait on
# the producer is needed to make progress, even with one worker.
options(threads = 1L)
block <- background(repeat {})
while (thread_status(block) == "queued") {}
job <- background(add, 19L)
left <- then(job, add)
right <- then(job, function(x) x * 2L)
total <- then(right, function(b, a) wait(a) + b, left)
rm(job, left, right)
invisible(gc())
stopifnot(cancel(block), identical(wait(total), 61L))

task <- background(bad)
dependent <- then(task, add)
stopifnot(inherits(tryCatch(wait(dependent), error = identity),
                   "thread_dependency_error"))

# A continuation and a worker-side wait both preserve reference
# identity. Neither requires a first wait in the foreground.
gate <- background(spin)
while (thread_status(gate) == "queued") {}
ptr <- new("externalptr")
parent <- background(identity, ptr)
child <- then(parent, identity)
stopifnot(cancel(gate), wait_any(list(child)) == 1)
fetch <- function(f) wait(f)
stopifnot(identical(wait(background(fetch, child)), ptr),
          identical(wait(child), ptr), identical(wait(parent), ptr))
cat("Worker failures, cancellation, reuse and composition passed\n")
