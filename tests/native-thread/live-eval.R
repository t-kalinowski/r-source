options(threads = 3L, threads.direct = TRUE, warn = 2)
invisible(compiler::enableJIT(0))

outer <- 7L
evaluate <- function(i) {
    held <- function(expr, ...) list(substitute(expr), substitute(list(...)))
    inner <- function(x) eval.parent(substitute(x + i))
    cmd <- substitute(k + outer, list(k = i))
    e <- new.env()
    evalq({ z <- i + 2L }, envir = e)
    list(eval(cmd), eval(quote(x + i), list(x = 11L)),
         eval(expression(i + 1L, i + 2L)), e$z, inner(4L),
         held(i * outer, stop("unused"), extra = 4L))
}
for (fn in list(evaluate, compiler::cmpfun(evaluate)))
    stopifnot(identical(mtlapply(1:12, fn), lapply(1:12, fn)))

# Retrieving the expression of a promise in a shared frame should
# neither evaluate it nor replace it with its cached value.
called <- FALSE
e <- new.env()
delayedAssign("x", { called <<- TRUE; 11L }, assign.env = e)
code <- substitute(x, e)
stopifnot(!called, identical(wait(background(substitute(x, e))), code), !called)
stopifnot(identical(e$x, 11L), called,
          identical(wait(background(substitute(x, e))), code),
          identical(wait(background(evalq(x + outer, e))), 18L))

# eval must still check its actual environment and primitive, even if
# the expression arrived as data or originated in a closure.
evaluate_in <- function(expr, target) eval(expr, target)
old <- getOption("digits")
for (expr in list(quote(y <- 1L), quote(x <- 2L), quote(options(digits = 3L)))) {
    job <- background(evaluate_in, expr, e)
    problem <- tryCatch(wait(job), error = identity)
    stopifnot(inherits(problem, "thread_error"))
}
stopifnot(!exists("y", e, inherits = FALSE), identical(e$x, 11L),
          identical(getOption("digits"), old), thread_info()$snapshot_workers == 0L)
cat("Worker eval, substitution, lexical parents and ownership checks passed\n")
