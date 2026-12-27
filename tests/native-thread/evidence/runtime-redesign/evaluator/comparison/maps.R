source("common.R")

straight <- function(i, alpha = 7L, beta = alpha + 5L, gamma = beta + 3L)
    list(i, c(missing(alpha), missing(beta), missing(gamma)),
         substitute(list(i, alpha, beta, gamma)), match.call(), sys.call(),
         alpha, beta, gamma, c(missing(alpha), missing(beta), missing(gamma)))
dots <- function(i, alpha = 7L, beta = alpha + 5L, ..., gamma = beta + 3L)
    list(i, c(missing(alpha), missing(beta), missing(gamma),
              missing(..1), missing(..2), missing(..4)),
         substitute(list(i, alpha, beta, ..., gamma)),
         match.call(), match.call(expand.dots = FALSE), sys.call(),
         alpha, beta, gamma, capture(list(...), missingArg),
         c(missing(alpha), missing(beta), missing(gamma)))
many <- function(i, ...) {
    f <- function(...) dots(i, ..., ...)
    list(matching(dots(i, ...)), matching(f(...)),
         matching(dots(i, 11L, ..., 13L)), matching(dots(i, ..., gamma = 25L)),
         matching(dots(i, , ..., )), matching(dots(i, beta = 21L, ...)))
}
context <- function(i, ...) {
    f <- parent.frame()
    list(evalq(c(missing(X), missing(FUN), missing(...), missing(..1)), f),
         capture(evalq(substitute(...()), f)), length(f$X), f$i,
         identical(f$FUN, context), substitute(i))
}

parset <- list(alist(), alist(1L, 2L), alist(alpha = 1L + 2L), alist(, , 1L),
               alist(, 2L, 3L, , 4L), alist(5L, 7L, 9L), alist(1L, , 8L),
               alist(1L, 2L, gamma = 3L), alist(5L, gamma = 6L, 8L),
               alist(5L, 7L, 9L, more = 12L))

callbacks <- c("straight", "dots", "many", "context")
out <- list()
for (mode in c("eval", "compiled")) {
    if (mode == "compiled")
        for (fn in callbacks) assign(fn, compiler::cmpfun(get(fn)))
    for (fn in callbacks) {
        for (i in seq_along(parset)) {
            for (width in c(0L, 1L, 3L)) {
                if (width) options(threads = width)
                args <- list(if (width) quote(mtlapply) else quote(lapply),
                             quote(list(quote(a + 1L), NULL, 4L, 3:4)), as.name(fn))
                expr <- as.call(c(args, parset[[i]]))
                out[[paste(mode, fn, i, width)]] <- capture(eval(expr), unused)
            }
        }
    }
}
saveRDS(out, path, compress = FALSE, version = 3L)
