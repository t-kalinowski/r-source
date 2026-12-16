options(threads.direct = TRUE, threads = 3L, warn = 2)

# A calling handler can observe an error before an exiting handler catches
# it. The intermediate frames run their own on.exit actions first.
handle <- function(i) {
    log <- character()
    note <- function(x) log <<- c(log, x)
    fail <- function() {
        on.exit(note("exit"))
        on.exit(note("after"), add = TRUE)
        stop("bad item ", i, call. = FALSE)
    }
    result <- tryCatch(
        withCallingHandlers(fail(), error = function(e) note("seen")),
        simpleError = function(e) {
            note("caught")
            list(e$message, e$call, inherits(e, "condition"))
        },
        finally = note("finally")
    )
    list(result, log)
}
for (fn in list(handle, compiler::cmpfun(handle))) {
    stopifnot(identical(wait(background(fn, 3L)), fn(3L)),
              identical(mtlapply(1:12, fn), lapply(1:12, fn)))
}

# Exercise the same unevaluated on.exit syntax on every worker. A large
# argument list combines exact, partial, positional and dots matching.
gather <- function(first, second, ..., last) list(first, second, list(...), last)
args <- setNames(as.list(1:100), rep("", 100))
names(args)[c(12, 37)] <- c("sec", "last")
calls <- lapply(1:3, function(i) do.call(background, c(list(gather), args)))
for (f in calls) stopifnot(identical(wait(f), do.call(gather, args)))

# Conditions from primitives use the same handler stack. A failure in
# an exiting handler is visible to its outer handler only.
check <- function(x) {
    outer <- tryCatch(tryCatch(x[[2L]], error = function(e) stop("outer")),
                      error = function(e) e$message)
    list(outer, tryCatch(x[[2L]], error = identity))
}
actual <- wait(background(check, 1L))
stopifnot(identical(actual[[1L]], "outer"),
          inherits(actual[[2L]], "subscriptOutOfBoundsError"),
          identical(actual[[2L]]$index, 2L))
stopifnot(identical(wait(background(tryCatch(42L, error = identity))), 42L))
cat("Worker handlers, nonlocal exits and cleanup order passed\n")
