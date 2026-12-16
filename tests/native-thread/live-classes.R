options(threads.direct = TRUE, threads = 3L, warn = 2)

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
cat("Worker condition constructors, attributes and copying passed\n")
