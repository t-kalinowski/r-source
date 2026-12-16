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

# An uncaught error is a result graph too. It keeps its original language
# object and extra fields and remains a failure on every wait.
bad <- background({ x <- 1L; x[[9L]] })
child <- then(bad, identity)
invisible(gc())
for (i in 1:2) {
    problem <- tryCatch(wait(bad), error = identity)
    stopifnot(inherits(problem, "subscriptOutOfBoundsError"),
              inherits(problem, "thread_error"), identical(problem$object, 1L),
              identical(problem$index, 9L), identical(conditionCall(problem), quote(x[[9L]])),
              identical(thread_status(bad), "failed"))
    invisible(gc())
}
problem <- tryCatch(wait(child), error = identity)
stopifnot(inherits(problem, "thread_dependency_error"),
          grepl("subscript", conditionMessage(problem), fixed = TRUE))

exit_error <- function() {
    on.exit(stop("cleanup", call. = FALSE))
    stop("original")
}
problem <- tryCatch(wait(background(exit_error)), error = identity)
stopifnot(inherits(problem, "simpleError"), inherits(problem, "thread_error"),
          identical(conditionMessage(problem), "cleanup"), is.null(conditionCall(problem)))
options(expressions = 120)
again <- function() again()
problem <- tryCatch(wait(background(again)), error = identity)
stopifnot(inherits(problem, "expressionStackOverflowError"),
          inherits(problem, "thread_error"), identical(wait(background(6L * 7L)), 42L))
cat("Worker handlers, nonlocal exits and cleanup order passed\n")
