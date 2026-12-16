# A deliberately small loader budget can leave only part of the requested
# pool available. The actual capacity depends on glibc and the linked DSOs.
options(threads = 8L, threads.direct = FALSE, warn = 2)
setting <- Sys.getenv("GLIBC_TUNABLES")
result <- tryCatch(wait(background(1L)), error = identity)
n <- thread_info()$workers
stopifnot(identical(Sys.getenv("GLIBC_TUNABLES"), setting))
if (n < 8L) {
    stopifnot(inherits(result, "error"),
              grepl(paste(n, "available"), conditionMessage(result), fixed = TRUE),
              thread_info()$pending == 0L)
    again <- tryCatch(background(2L), error = identity)
    stopifnot(inherits(again, "error"), thread_info()$workers == n)
} else stopifnot(identical(result, 1L))
if (n) {
    options(threads = n)
    jobs <- lapply(seq_len(n), function(i) background(repeat {}))
    while (any(vapply(jobs, thread_status, "") == "queued")) {}
    ids <- vapply(jobs, function(f) thread_info(f)[["worker"]], 0)
    stopifnot(identical(sort(ids), as.double(seq_len(n))),
              all(vapply(jobs, cancel, FALSE)))
    for (f in jobs) stopifnot(inherits(try(wait(f), silent = TRUE), "try-error"))
}
cat("Available workers after loader initialization:", n, "\n")
