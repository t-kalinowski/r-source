options(threads = 2L, warn = 2)
direct <- isTRUE(getOption("threads.direct", TRUE))
df <- data.frame(id = 1:10, group = gl(2L, 5L))

# Start with the still-lazy attached binding, then the namespace and
# already resolved functions. The S3 methods belong to that namespace.
first <- background(head(df, 2L))
last <- background(utils::tail(df, 3L))
stopifnot(identical(wait(first), head(df, 2L)),
          identical(wait(last), tail(df, 3L)))
items <- list(1:9, letters, df, matrix(1:16, ncol = 4L))
for (fun in list(head, utils::tail, compiler::cmpfun(function(x, n) utils::head(x, n)))) {
    stopifnot(identical(mtlapply(items, fun, n = -1L), lapply(items, fun, n = -1L)))
}
f <- background(utils::head)
stopifnot(identical(environment(wait(f)), asNamespace("utils")),
          identical(wait(then(f, function(fun) fun(df))), head(df)))

# The local promise shadows the export. Only a snapshot can force
# its own copy of that promise.
shadow <- function() {
    delayedAssign("head", function(x) x + 1L)
    background(head(4L))
}
answer <- tryCatch(wait(shadow()), error = identity)
if (direct) {
    stopifnot(inherits(answer, "thread_error"),
              grepl("cannot force shared promise 'head'", conditionMessage(answer), fixed = TRUE))
} else stopifnot(identical(answer, 5L))

# Loading utility functions grants no file access.
bad <- tryCatch(wait(background(utils::read.csv("unused.csv"))), error = identity)
msg <- if (direct) "'file' is not supported in a shared-heap worker" else
    "primitive 'file' is not supported in a background interpreter"
stopifnot(inherits(bad, "thread_error"),
          grepl(msg, conditionMessage(bad), fixed = TRUE),
          identical(wait(background(utils::tail(1:4, 2L))), 3:4))
cat("Utility functions, lazy bindings and S3 method tables passed\n")
