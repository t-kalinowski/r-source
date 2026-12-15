options(threads = 2L, warn = 2)

# UseMethod selects bindings by name, even though none of the method
# names occur as symbols in the submitted code.
describe <- function(x, ...) UseMethod("describe")
prefix <- "old"
describe.ordered <- function(x, ...) paste("ordered", NextMethod())
describe.factor <- function(x, ...) paste(prefix, as.character(x), ...)
describe.numeric <- function(x, ...) x * 10
describe.default <- function(x, ...) typeof(x)
items <- list(ordered("a"), factor("b"), 2, "text")
expected <- lapply(items, describe, label = "value")
job <- background(lapply(items, describe, label = "value"))
prefix <- "new"
stopifnot(identical(wait(job), expected),
          identical(mtlapply(items, describe, label = "value"),
                    lapply(items, describe, label = "value")))

# A method in the calling frame takes precedence. A method defined in the
# worker takes precedence over both. Neither can escape to a later job.
local_call <- function(x) {
    describe.factor <- function(x, ...) "local"
    background(describe(x))
}
x <- factor("b")
stopifnot(identical(wait(local_call(x)), "local"),
          identical(wait(background({
              describe.factor <- function(x, ...) "worker"
              describe(x)
          })), "worker"),
          identical(wait(background(describe(x))), "new b"))

# Recognize the generic via its UseMethod call even when the function is
# aliased. Non-functions with the same prefix are unrelated data.
alias <- describe
describe.unrelated <- stdout()
stopifnot(identical(wait(background(alias(x))), "new b"))
rm(describe.factor)
stopifnot(identical(wait(background(describe(x))), "integer"))

# Looking for the boundary of a lexical scope must not evaluate an
# unrelated active binding, even one with a namespace-like name.
probe <- function() {
    called <- FALSE
    makeActiveBinding(".__NAMESPACE__.", function() {
        called <<- TRUE
        NULL
    }, environment())
    score <- function(x) UseMethod("score")
    score.numeric <- function(x) x + 1L
    task <- background(score(2L))
    stopifnot(!called)
    task
}
stopifnot(identical(wait(probe()), 3L))
cat("Lexical S3 methods, NextMethod, aliases and job isolation passed\n")
