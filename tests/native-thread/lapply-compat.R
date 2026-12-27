options(warn = 2, threads = 2L)
inputs <- list(integer(), list(), setNames(list(), character()),
               setNames(as.list(1:6), letters[1:6]),
               list(a = 1L, b = NULL, c = 3L),
               c(one = 1, two = 2, three = 3))
fun <- function(x, offset, multiply = 2L) {
    if (is.null(x)) NULL else (x + offset) * multiply
}
for (x in inputs) {
    expected <- lapply(x, fun, offset = 10L, multiply = 3L)
    actual <- mtlapply(x, fun, offset = 10L, multiply = 3L)
    stopifnot(identical(actual, expected))
}
stopifnot(identical(mtlapply(list(a = 1L, b = 2L), function(x) NULL),
                    lapply(list(a = 1L, b = 2L), function(x) NULL)))
stopifnot(identical(mtlapply(1:6, identity), lapply(1:6, identity)))
stopifnot(identical(mtlapply(1:6, "identity"), lapply(1:6, "identity")))

# FUN may keep the apply frame alive after the loop has returned.
capture <- function(item) {
    caller <- parent.frame()
    arg <- substitute(item)
    function() list(item, arg, caller$X, caller$FUN)
}
x <- list(quote(a + b), NULL, 3L)
for (fn in list(capture, compiler::cmpfun(capture))) {
    expected <- lapply(x, fn)
    actual <- mtlapply(x, fn)
    invisible(gc())
    for (i in seq_along(x))
        stopifnot(identical(actual[[i]](), expected[[i]]()))
}
stopifnot(identical(mtlapply(x, bquote), lapply(x, bquote)))

# An as.list() method can return a list that still has a class.
# lapply() copies its names attribute without calling a names() method.
as.list.named_input <- function(x, ...) x
names.named_input <- function(x) c("first", "second")
x <- structure(list(a = 1L, b = 2L), class = "named_input")
for (width in c(1L, 2L)) {
    options(threads = width)
    stopifnot(identical(mtlapply(x, identity), lapply(x, identity)))
}

# Forwarded arguments remain promises. Parallel calls may first use
# different arguments in either order, but each value is shared.
pick <- function(i, a, b, unused) c(i, a, b)
forward <- function(x, ...) mtlapply(x, pick, ...)
for (width in c(1L, 4L)) {
    options(threads = width)
    for (x in list(1:6, integer())) {
        seen <- character()
        record <- function(name, value) {
            if (width > 1L) stopifnot(thread_info()$pending > 0L)
            seen <<- c(seen, name)
            value
        }
        out <- forward(x, b = record("b", 1L), unused = stop("unused"),
                       a = record("a", 3L))
        stopifnot(identical(sort(seen), if (length(x)) c("a", "b") else character()),
                  identical(out, lapply(x, pick, a = 3L, b = 1L, unused = stop("unused"))),
                  identical(mtlapply(x, function(i, y) substitute(y), y = stop("unused")),
                            lapply(x, function(i, y) substitute(y), y = stop("unused"))))
    }
}

# Forwarding a promise from inside its own evaluation is recursive.
# The map cannot wait for another input to complete this promise.
recursive <- function(map, read) {
    run <- NULL
    forward <- function(...) {
        run <<- function() map(1L, read, ...)
        ..1
    }
    tryCatch(forward(run()), error = identity)
}
direct <- function(i, y) y
expected <- recursive(lapply, direct)
stopifnot(inherits(expected, "error"))
for (read in list(direct, function(i, y) wait(background(y)),
                  function(i, ...) wait(background(..1)))) {
    actual <- recursive(mtlapply, read)
    stopifnot(inherits(actual, "error"),
              identical(conditionMessage(actual), conditionMessage(expected)))
}
cat("mtlapply names, lazy dots, empty inputs and NULL results passed\n")
