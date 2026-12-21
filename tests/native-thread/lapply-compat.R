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

# Extra arguments run once in call order, before any input is processed.
# This contract is independent of width, length and which arguments FUN uses.
pick <- function(i, a, b, unused) c(i, a, b)
forward <- function(x, ...) mtlapply(x, pick, ...)
for (width in c(1L, 4L)) {
    options(threads = width)
    for (x in list(1:6, integer())) {
        seen <- character()
        record <- function(name) {
            stopifnot(thread_info()$pending == 0L)
            seen <<- c(seen, name)
            length(seen)
        }
        out <- forward(x, b = record("b"), unused = record("unused"), a = record("a"))
        stopifnot(identical(seen, c("b", "unused", "a")),
                  identical(out, lapply(x, pick, a = 3L, b = 1L, unused = stop("unused"))))
        failure <- tryCatch(forward(x, unused = stop("unused dot")), error = identity)
        stopifnot(identical(conditionMessage(failure), "unused dot"),
                  thread_info()$pending == 0L)
    }
}
cat("mtlapply names, eager dots, empty inputs and NULL results passed\n")
