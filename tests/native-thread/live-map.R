options(threads.direct = TRUE, threads = 1L, warn = 2)

calls <- 0L
visit <- function(i) calls <<- calls + 1L
stopifnot(identical(mtlapply(1:3, visit), as.list(1:3)), calls == 3L,
          thread_info()$workers == 0L)

options(threads = 3L)
e <- new.env(parent = emptyenv())
e$n <- 42L
values <- rep(list(e), 37L)
stopifnot(identical(mtlapply(values, identity), values),
          thread_info()$snapshot_workers == 0L)

# Each batch owns its loop index. A returned closure may retain it.
closures <- mtlapply(1:37, function(i) function() i)
invisible(gc())
stopifnot(identical(vapply(closures, function(f) f(), 0L), 1:37))

x <- setNames(1:37, rep(c("one", "", "one", NA), length.out = 37))
f <- function(i, unused) if (i %% 3L) i + e$n else NULL
for (input in list(x, as.list(x), list(), integer()))
    stopifnot(identical(mtlapply(input, f, unused = stop("unused")),
                        lapply(input, f, unused = stop("unused"))))

bad <- tryCatch(mtlapply(values, function(x) x$n <- 0L), thread_error = identity)
stopifnot(inherits(bad, "thread_error"), e$n == 42L)

# A failed batch cancels its siblings even when another map slot spins.
other <- background(repeat {})
while (thread_status(other) == "queued") {}
failed <- tryCatch(mtlapply(1:3, function(i) {
    if (i == 2L) stop("map stopped")
    repeat {}
}), thread_error = identity)
while (thread_info()$pending > 1L) thread_poll()
stopifnot(identical(conditionMessage(failed), "map stopped"),
          thread_status(other) == "running", cancel(other),
          inherits(tryCatch(wait(other), error = identity), "thread_cancelled"),
          thread_info()$snapshot_workers == 0L)
cat("Direct map identity, indexing, order, lazy arguments and cancellation passed\n")
