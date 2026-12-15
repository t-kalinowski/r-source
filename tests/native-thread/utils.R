options(threads = 2L, warn = 2)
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

# A lexical shadow has priority. A promise named like an export is
# still a user promise. Loading utility functions grants no file access.
shadow <- function() {
    delayedAssign("head", function(x) x + 1L)
    background(head(4L))
}
stopifnot(identical(wait(shadow()), 5L))
bad <- tryCatch(wait(background(utils::read.csv("unused.csv"))), error = identity)
stopifnot(inherits(bad, "thread_error"),
          grepl("not supported in a background interpreter", conditionMessage(bad)),
          identical(wait(background(utils::tail(1:4, 2L))), 3:4))
cat("Worker-local utils exports, lazy bindings and S3 method tables passed\n")
