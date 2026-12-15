options(threads = 1L, warn = 2)
stopifnot(is.null(wait_any(list())))
hold <- background(repeat {})
while (thread_status(hold) == "queued") {}
success <- background(1L)
failure <- background(stop("failed"))
dropped <- background(2L)
stopifnot(cancel(dropped), wait_any(list(hold, success, failure, dropped)) == 4,
          !resolved(hold), cancel(hold))
problem <- tryCatch(wait(failure), error = identity)
stopifnot(inherits(problem, "thread_error"), resolved(success), resolved(failure),
          wait_any(list(failure, success, hold, dropped)) == 4,
          wait_any(list(failure, success, hold)) == 3,
          wait_any(list(failure, success, success)) == 2,
          wait_any(list(failure)) == 1,
          identical(wait(success), 1L), !cancel(success))
# An invalid element is an error even if another handle is already ready.
for (invalid in list(NULL, 1L, success, list(success, NULL)))
    stopifnot(inherits(try(wait_any(invalid), silent = TRUE), "try-error"))
cat("Completion order, duplicates, cancellation and collection validation passed\n")
