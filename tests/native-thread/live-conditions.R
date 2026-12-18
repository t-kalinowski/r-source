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
# Compatibility mode captures expression bindings at submission. It
# cannot change the semantics of an explicit function invocation.
options(threads = 1L, threads.direct = FALSE)
gate <- background(spin)
while (thread_status(gate) == "queued") {}
x <- 5L
read <- function() x
snap <- background(add(x))
direct <- background(read)
x <- 9L
stopifnot(cancel(gate), identical(wait(snap), 6L), identical(wait(direct), 9L),
          thread_info(snap)[["direct"]] == 0, thread_info(direct)[["direct"]] == 1)

options(threads = 2L)
job <- background(add, 20L)
stopifnot(identical(wait(job), 21L))
stopifnot(identical(wait(then(job, add)), 22L),
          identical(wait(background(wait(job) * 2L)), 42L))

# Register a diamond before the direct producer has begun. No wait on
# the producer is needed to make progress, even with one worker.
options(threads = 1L)
block <- background(repeat {}, shared = FALSE)
while (thread_status(block) == "queued") {}
job <- background(add, 19L)
left <- then(job, add)
right <- background(wait(job) * 2L)
total <- background(wait(left) + wait(right))
rm(job, left, right)
invisible(gc())
stopifnot(cancel(block), identical(wait(total), 61L))

task <- background(bad)
dependent <- then(task, add)
stopifnot(inherits(tryCatch(wait(dependent), error = identity),
                   "thread_dependency_error"))

# If a snapshot cannot represent a value, its failure is local to those
# consumers. An external pointer can pass through a direct call as data.
gate <- background(spin)
while (thread_status(gate) == "queued") {}
ptr <- new("externalptr")
parent <- background(identity, ptr)
direct <- then(parent, identity)
snapshot <- background(wait(parent))
reported <- capture.output({
    stopifnot(cancel(gate))
    err <- tryCatch(wait(snapshot), error = identity)
}, type = "message")
stopifnot(!length(reported), inherits(err, "thread_dependency_error"),
          identical(wait(direct), ptr), identical(wait(parent), ptr))

# A snapshot needs its first reconstruction and warning delivery on the
# owning session. The cached result can then be read like any other value.
snap <- background(42L, shared = FALSE)
fetch <- function(f) wait(f)
stopifnot(wait_any(list(snap)) == 1)
rejects(background(fetch, snap), "snapshot result")
stopifnot(identical(wait(snap), 42L), identical(wait(background(fetch, snap)), 42L))
options(threads.direct = TRUE)
detached <- background(40L + 2L, shared = FALSE)
stopifnot(thread_info(detached)[["direct"]] == 0, identical(wait(detached), 42L))
cat("Worker failures, cancellation, reuse and composition passed\n")
