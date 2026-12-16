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

x <- setNames(1:137, rep(c("one", "", "one", NA), length.out = 137))
f <- function(i, unused) if (i %% 3L) i + e$n else NULL
for (input in list(x, as.list(x), list(), integer()))
    stopifnot(identical(mtlapply(input, f, unused = stop("unused")),
                        lapply(input, f, unused = stop("unused"))))

# Dots belong to this call. Force each on demand only once across all
# batches, with ordinary evaluation in the caller, including GC and errors.
calls <- 0L
forward <- function(...) mtlapply(x, function(i, a, b, unused)
    if (i == 1L) NULL else list(i + a, b), ...)
out <- forward(a = { calls <<- calls + 1L; gc(); 7L }, b = e,
               unused = stop("unused"))
stopifnot(calls == 1L, identical(out, lapply(x, function(i)
    if (i == 1L) NULL else list(i + 7L, e))))

calls <- 0L
late <- mtlapply(1:13, function(i, y) function() y, y = {
    calls <<- calls + 1L
    e
})
invisible(gc())
stopifnot(calls == 0L, identical(late[[1]](), e), identical(late[[13]](), e),
          calls == 1L)

# The permission to force a dot does not extend to another closure's dots.
make <- function(...) function(i, y) ..1 + y
chose <- FALSE
read <- make({ chose <<- TRUE; 1L })
bad <- tryCatch(mtlapply(1:20, read, y = 1L), thread_error = identity)
stopifnot(inherits(bad, "thread_error"), !chose)

problem <- errorCondition("bad dot", class = "dot_error")
bad <- tryCatch(mtlapply(1:20, function(i, y) y, y = stop(problem)),
                error = identity)
stopifnot(identical(bad, problem))
while (thread_info()$pending) thread_poll()
stopifnot(identical(mtlapply(1:20, `+`, 1L), as.list(2:21)))

bad <- tryCatch(mtlapply(values, function(x) x$n <- 0L), thread_error = identity)
stopifnot(inherits(bad, "thread_error"), e$n == 42L)

# A failed batch cancels its siblings even when another map slot spins.
other <- background(repeat {})
while (thread_status(other) == "queued") {}
blocked <- tryCatch(mtlapply(1:3, function(i, y) y, y = wait(other)),
                    error = identity)
stopifnot(grepl("cannot block", conditionMessage(blocked), fixed = TRUE))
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
