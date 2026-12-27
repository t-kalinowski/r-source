# Fill the pool before shrinking it with work still running.
options(threads = 8L, warn = 2)
spin <- function() repeat {}
jobs <- lapply(seq_len(8L), function(i) background(spin))
while (any(vapply(jobs, thread_status, "") == "queued")) {}
stopifnot(thread_info()$workers == 8L,
          identical(sort(vapply(jobs, function(f) thread_info(f)[["worker"]], 0)),
                    as.double(seq_len(8L))))

# Reducing the width and submitting work while every thread is busy
# must not block the caller.
options(threads = 1L)
invisible(gc())
before <- thread_info()
queued <- background(spin)
after_submit <- thread_info()
stopifnot(thread_status(queued) == "queued",
          identical(after_submit$park_seconds, before$park_seconds),
          inherits(queued, "thread_future"), cancel(queued))
after <- background(40L + 2L)
stopifnot(!resolved(after), thread_status(after) == "queued",
          all(vapply(jobs, cancel, FALSE)))
stopifnot(wait(after) == 42L)
for (f in jobs)
    stopifnot(inherits(tryCatch(wait(f), error = identity), "thread_cancelled"))
options(threads = 8L)
add <- function(x) x + 1L
stopifnot(identical(wait(background(add, 1L)), 2L),
          thread_info()$workers == 8L)

# The second worker parks on a continuation of the first. Reduce the
# width before cancelling the continuation. The first worker has to
# yield the sole slot, then recover it at a checkpoint on the second.
options(threads = 1L)
gate <- new.env(parent = emptyenv())
first <- background({ while (is.null(gate$go)) {} ; 42L })
while (thread_status(first) == "queued") thread_poll()
other <- then(first, identity)
options(threads = 2L)
second <- background({
    i <- wait_any(list(other))
    gate$go <- TRUE
    while (is.null(gate$start)) {}
    gate$child <- background(43L)
    list(i, wait(gate$child))
})
while (!resolved(second) && !thread_info(second)[["waiting"]]) thread_poll()
stopifnot(!resolved(second), thread_info(first)[["worker"]] == 1,
          thread_info(second)[["worker"]] == 2)
options(threads = 1L)
invisible(thread_event_fd())
invisible(gc())
stopifnot(cancel(other), identical(wait(first), 42L))

# Only worker one can start fresh jobs. When worker two parks again,
# its requested child should get the slot ahead of an unrelated job.
queued <- background(44L)
stopifnot(thread_status(queued) == "queued")
gate$start <- TRUE
stopifnot(identical(wait(second), list(1, 43L)),
          thread_info(second)[["worker"]] == 2,
          identical(wait_any(list(gate$child, queued)), 1),
          identical(wait(queued), 44L))
cat("Pool resized with all eight workers occupied\n")
