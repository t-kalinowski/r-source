# A pool used only for closure invocations has no dependency on isolated
# loader namespaces. Hold all its slots concurrently without a timer.
options(threads = 8L, warn = 2)
spin <- function() repeat {}
jobs <- lapply(seq_len(8L), function(i) background(spin))
while (any(vapply(jobs, thread_status, "") == "queued")) {}
stopifnot(thread_info()$workers == 8L, thread_info()$snapshot_workers == 0L,
          identical(sort(vapply(jobs, function(f) thread_info(f)[["worker"]], 0)),
                    as.double(seq_len(8L))))

# Reducing the width and submitting snapshot work while every thread is
# busy must not block the caller. The same pool can serve both paths.
options(threads = 1L)
invisible(gc())
before <- thread_info()
queued <- background(spin)
after_submit <- thread_info()
stopifnot(thread_status(queued) == "queued",
          identical(after_submit$park_seconds, before$park_seconds),
          inherits(queued, "thread_future"), cancel(queued))
after <- background(40L + 2L, shared = FALSE)
stopifnot(!resolved(after), thread_info()$snapshot_workers == 1L,
          all(vapply(jobs, cancel, FALSE)))
stopifnot(wait(after) == 42L)
for (f in jobs)
    stopifnot(inherits(tryCatch(wait(f), error = identity), "thread_cancelled"))
options(threads = 8L)
add <- function(x) x + 1L
stopifnot(identical(wait(background(add, 1L)), 2L),
          thread_info()$snapshot_workers == 1L)
cat("Direct workers started independently of loader capacity\n")
