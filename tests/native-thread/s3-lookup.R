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
stopifnot(identical(wait(job), expected))
prefix <- "new"
stopifnot(identical(mtlapply(items, describe, label = "value"),
                    lapply(items, describe, label = "value")))

# A method in the calling frame takes precedence. A method defined in the
# worker takes precedence over both. Neither can escape to a later job.
local_call <- function(x) {
    force(x)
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

# An alias still dispatches by generic name.
alias <- describe
describe.unrelated <- stdout()
stopifnot(identical(wait(background(alias(x))), "new b"))
rm(describe.factor)
stopifnot(identical(wait(background(describe(x))), "integer"))

# S3 dispatch asks topenv() about the namespace. This must not run a
# shared active binding on either thread.
probe <- function() {
    called <- FALSE
    makeActiveBinding(".__NAMESPACE__.", function() {
        called <<- TRUE
        NULL
    }, environment())
    score <- function(x) UseMethod("score")
    score.numeric <- function(x) x + 1L
    task <- background(score(2L))
    failure <- tryCatch(wait(task), error = identity)
    # conditionMessage() also dispatches via S3 in the caller.
    rm(".__NAMESPACE__.", envir = environment())
    stopifnot(inherits(failure, "thread_error"),
              grepl("active binding '.__NAMESPACE__.'", conditionMessage(failure),
                    fixed = TRUE), !called)
}
probe()
cat("Lexical S3 methods, NextMethod, aliases and job isolation passed\n")
