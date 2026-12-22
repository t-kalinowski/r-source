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

# The bundled implementation recursively checks the current C stack.
# A worker has different bounds even after switching to the session heap.
size <- function(x) as.numeric(utils::object.size(x))
stopifnot(identical(wait(background(size, df)), size(df)),
          identical(mtlapply(items, size), lapply(items, size)))

# A local promise shadows the export but belongs to the caller.
shadow <- function() {
    delayedAssign("head", function(x) x + 1L)
    background(head(4L))
}
answer <- tryCatch(wait(shadow()), error = identity)
stopifnot(inherits(answer, "thread_error"),
          grepl("cannot force shared promise 'head'", conditionMessage(answer), fixed = TRUE))
# A utility that opens an input file uses the ordinary connection table.
path <- tempfile()
write.csv(df, path, row.names = FALSE)
stopifnot(identical(wait(background(utils::read.csv(path))), utils::read.csv(path)),
          identical(wait(background(utils::tail(1:4, 2L))), 3:4))
unlink(path)
cat("Utility functions, lazy bindings and S3 method tables passed\n")
