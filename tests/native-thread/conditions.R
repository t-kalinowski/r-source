options(threads = 2L, warn = 2)
failure <- function(x) {
    stop(errorCondition("missing observation", index = x, class = "missing_measurement",
                        call = quote(check_input(x))))
}
for (fn in list(failure, compiler::cmpfun(failure))) {
    f <- background(fn(9L))
    for (i in 1:2) {
        got <- tryCatch(wait(f), missing_measurement = identity, error = identity)
        stopifnot(inherits(got, "missing_measurement"), inherits(got, "thread_error"),
                  identical(conditionMessage(got), "missing observation"),
                  identical(conditionCall(got), quote(check_input(x))),
                  identical(got$index, 9L), identical(thread_status(f), "failed"))
    }
    child <- then(f, function(x) stop("should never execute"))
    got <- tryCatch(wait(child), thread_dependency_error = identity)
    stopifnot(inherits(got, "thread_error"),
              grepl("missing observation", conditionMessage(got), fixed = TRUE))
}
got <- tryCatch(wait(background(stop("plain error", call. = FALSE))), simpleError = identity)
stopifnot(inherits(got, "thread_error"), identical(conditionMessage(got), "plain error"),
          is.null(conditionCall(got)))
got <- tryCatch(mtlapply(1:3, failure), missing_measurement = identity)
stopifnot(inherits(got, "thread_error"), got$index %in% 1:3)
f <- background(repeat {})
stopifnot(cancel(f))
got <- tryCatch(wait(f), thread_cancelled = identity)
stopifnot(inherits(got, "thread_error"), inherits(got, "error"))
# Returning a handled condition is a successful ordinary result.
f <- background(tryCatch(stop("handled"), error = identity))
stopifnot(inherits(wait(f), "simpleError"), identical(thread_status(f), "succeeded"),
          identical(conditionMessage(wait(f)), "handled"))
stopifnot(identical(wait(background(3 + 4)), 7))
cat("Typed worker errors, cancellation, dependencies and handled results passed\n")
