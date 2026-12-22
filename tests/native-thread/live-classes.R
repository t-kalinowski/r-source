options(threads = 3L, warn = 2)

build <- function(i) {
    error <- errorCondition("bad value", index = i, class = "bad_value",
                            call = quote(check(i)))
    warn <- warningCondition("inexact", index = i, class = "precision")
    list(error, warn, attributes(error), attributes(warn), nargs())
}
for (fn in list(build, compiler::cmpfun(build)))
    stopifnot(identical(mtlapply(1:24, fn), lapply(1:24, fn)))

# Attributes on ordinary input values are subject to copy-on-modify.
change <- function(x) { attributes(x) <- list(label = "new"); x }
x <- structure(1:140, label = "old")
stopifnot(identical(wait(background(change, x)), change(x)),
          identical(attr(x, "label"), "old"))
e <- new.env()
attr(e, "label") <- "old"
problem <- tryCatch(wait(background(change, e)), error = identity)
stopifnot(inherits(problem, "thread_error"), identical(attr(e, "label"), "old"))
local <- function() {
    e <- new.env()
    attributes(e) <- list(label = "private")
    attributes(e)
}
stopifnot(identical(wait(background(local)), local()))

# A borrowed condition retains its extra field and is never retagged in place.
err <- errorCondition("borrowed", origin = e, class = "custom",
                      call = quote(fetch(x)))
f <- background(stop, err)
for (i in 1:2) {
    got <- tryCatch(wait(f), custom = identity, error = identity)
    stopifnot(inherits(got, "custom"), inherits(got, "thread_error"),
              identical(conditionMessage(got), "borrowed"),
              identical(conditionCall(got), quote(fetch(x))),
              identical(got$origin, e), !inherits(err, "thread_error"))
}

# A calling handler sees each condition exactly once. An exiting handler
# receives the original object, without a future class.
handle <- function(i) {
    log <- character()
    note <- function(c) log <<- c(log, conditionMessage(c))
    value <- tryCatch(withCallingHandlers({
        signalCondition(simpleCondition("note"))
        warning(warningCondition("inexact", class = "precision", index = i))
        stop(errorCondition("problem", class = "bad_value", index = i))
    }, condition = function(c) {
        note(c)
        if (inherits(c, "precision")) invokeRestart("muffleWarning")
    }), bad_value = identity)
    list(log, value)
}
for (fn in list(handle, compiler::cmpfun(handle)))
    stopifnot(identical(mtlapply(1:12, fn), lapply(1:12, fn)))

warn <- warningCondition("borrowed", origin = e, class = "custom_warning")
options(warn = 0L)
f <- background(warning, warn)
seen <- list()
withCallingHandlers(wait(f), custom_warning = function(w) {
    seen[[length(seen) + 1L]] <<- w
    invokeRestart("muffleWarning")
})
stopifnot(identical(seen, list(warn)), identical(wait(f), "borrowed"))
options(warn = 2L)
recover <- function(i) withRestarts(invokeRestart("retry", i), retry = function(x) x + 1L)
recover_exclusive <- function(i) {
    getwd()
    recover(i)
}
stopifnot(identical(wait(background(recover_exclusive, 3L)), 4L))
stopifnot(identical(wait(background(recover, 41L)), 42L))
cat("Worker condition constructors, typed signalling, restarts and copying passed\n")
