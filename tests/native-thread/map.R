options(threads = 1L, warn = 2)
# A width of one uses ordinary lapply semantics, including caller-side effects.
counter <- 0L
visit <- function(x) {
    counter <<- counter + 1L
    list(value = x, index = counter)
}
x <- list(a = "x", b = NULL, c = 5L)
expected <- lapply(x, visit)
counter <- 0L
stopifnot(identical(mtlapply(x, visit), expected), counter == 3L,
          thread_info()$workers == 0L)

# Uneven batches must preserve names, order and actual NULL elements.
options(threads = 3L)
retained <- background(42L)
stopifnot(identical(wait(retained), 42L), thread_info()$live_tasks == 1L)

# A map owns its batches. No collection should be needed to retire
# their task records, even when the returned list stays reachable.
xs <- setNames(1:200, paste0("item", 1:200))
increment <- function(x) x + 1L
for (fun in list(increment, compiler::cmpfun(increment))) {
    result <- mtlapply(xs, fun)
    stopifnot(identical(result, lapply(xs, fun)),
              thread_info()$pending == 0L, thread_info()$live_tasks == 1L,
              identical(wait(retained), 42L))
}

f <- function(x, offset, unused) if (x %% 3L) x + offset else NULL
for (n in c(1L, 13L, 101L, 4097L)) {
    x <- setNames(seq_len(n), rep(c("a", "", "a", NA), length.out = n))
    for (values in list(x, as.list(x))) {
        stopifnot(identical(mtlapply(values, f, offset = 3L, unused = stop("unused")),
                            lapply(values, f, offset = 3L, unused = stop("unused"))))
    }
}
stopifnot(identical(mtlapply(1:1000, "identity"), as.list(1:1000)))

# Let a warning handler collect and re-enter the scheduler while the
# outer map is still waiting. An escaping handler must cancel siblings.
options(warn = 0L)
observed <- 0L
warn_once <- function(i) {
    if (i == 1L) warning("first batch")
    i
}
outer <- withCallingHandlers(mtlapply(1:31, warn_once), warning = function(w) {
    stopifnot(identical(conditionMessage(w), "first batch"))
    observed <<- observed + 1L
    invisible(gc())
    stopifnot(identical(mtlapply(1:20, identity), as.list(1:20)))
    invokeRestart("muffleWarning")
})
stopifnot(identical(outer, as.list(1:31)), observed == 1L, thread_info()$live_tasks == 1L)
escaped <- tryCatch(mtlapply(1:12, function(i) {
    if (i == 2L) warning("leave map") else repeat {}
    i
}), warning = identity)
while (thread_info()$pending) thread_poll()
thread_poll()
stopifnot(identical(conditionMessage(escaped), "leave map"),
          thread_info()$live_tasks == 1L, identical(wait(retained), 42L))
options(warn = 2L)

failed <- try(mtlapply(1:100, function(x) {
    if (x == 25L) stop("element error")
    x
}), silent = TRUE)
stopifnot(inherits(failed, "try-error"), grepl("element error", failed),
          identical(wait(background(123L)), 123L))
# Completion of a later slot must propagate its error and cancel only
# the unfinished work belonging to this call, even if an earlier slot
# would wait forever.
other <- background(repeat {})
while (thread_status(other) == "queued") {}
failed <- tryCatch(mtlapply(1:3, function(x) {
    if (x == 2L) stop("map stopped")
    repeat {}
}), error = identity)
while (thread_info()$pending > 1L) {}
stopifnot(inherits(failed, "thread_error"), conditionMessage(failed) == "map stopped",
          thread_status(other) == "running", cancel(other),
          inherits(tryCatch(wait(other), error = identity), "thread_cancelled"))
cat("Serial fast path and ordered batched mapping passed\n")
