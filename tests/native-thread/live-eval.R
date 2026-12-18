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

# eval uses the supplied frame for assignments, including when the
# expression arrived as data. Session options are a separate operation.
evaluate_in <- function(expr, target) eval(expr, target)
old <- getOption("digits")
stopifnot(identical(wait(background(evaluate_in, quote(y <- 1L), e)), 1L),
          identical(wait(background(evaluate_in, quote(x <- 2L), e)), 2L),
          identical(e$y, 1L), identical(e$x, 2L))
job <- background(evaluate_in, quote(options(digits = 3L)), e)
stopifnot(inherits(tryCatch(wait(job), error = identity), "thread_error"),
          identical(getOption("digits"), old), thread_info()$snapshot_workers == 0L)
cat("Worker eval, substitution, lexical parents and ownership checks passed\n")
