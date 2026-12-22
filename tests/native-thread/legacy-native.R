options(threads = 3L, warn = 2)
library(threadpolicy)
roundtrip <- getDLLRegisteredRoutines("threadpolicy")$.Call$native_roundtrip

call <- function(i) {
    local <- rep(i, 50L)
    result <- .Call(roundtrip, environment(), function(x) {
        gc()
        x + local
    }, local)
    list(result[[1L]], result[[2L]], local)
}
expected <- function(i) list(FALSE, rep(i + i, 50L), rep(i, 50L))
stopifnot(isTRUE(call(1L)[[1L]]))

for (fn in list(call, compiler::cmpfun(call))) {
    job <- background(fn, 10L)
    stopifnot(identical(wait(job), expected(10L)),
              thread_info(job)[["exclusive"]] == 1,
              thread_info(job)[["native_calls"]] == 1)
    stopifnot(identical(mtlapply(1:12, fn), lapply(1:12, expected)))
}

# A callback can catch errors and re-enter R. An uncaught error releases
# the interpreter even when a handler unwinds the native call.
test <- function(x) native_callback(function() {
    if (x == 3L) stop("inside callback")
    native_callback(function() x + 1L)
})
stopifnot(identical(wait(background(test, 2L)), 3L))
err <- tryCatch(wait(background(test, 3L)), error = identity)
stopifnot(inherits(err, "thread_error"), conditionMessage(err) == "inside callback",
          identical(wait(background(tryCatch(test(3L), error = conditionMessage))),
                    "inside callback"),
          identical(wait(background(10L + 1L)), 11L))

# An unsupported operation can escape past a promise that was first
# forced inside a native callback. The session must be able to retry it.
attempt <- new.env()
attempt$first <- TRUE
delayedAssign("delayed", {
    if (attempt$first) {
        attempt$first <- FALSE
        setwd("/")
    }
    42L
})
err <- tryCatch(wait(background(native_callback(function() delayed))),
                error = identity)
stopifnot(inherits(err, "thread_error"), grepl("setwd", conditionMessage(err)),
          !attempt$first, identical(suppressWarnings(delayed), 42L))

cat("Stock native registration, calling thread, nested GC and errors passed\n")
