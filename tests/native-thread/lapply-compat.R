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
# Do not force an unused dot argument merely to schedule a call.
stopifnot(identical(mtlapply(1:6, function(x, unused) x, unused = stop("unused dot")),
                    lapply(1:6, function(x, unused) x, unused = stop("unused dot"))))
stopifnot(identical(mtlapply(1:6, "identity"), lapply(1:6, "identity")))
cat("mtlapply/lapply names, dots, empty inputs, NULL results, and lazy dots passed\n")
