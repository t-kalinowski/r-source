source("common.R")

straight <- function(alpha = 7L, beta = alpha + 5L, gamma = beta + 3L)
    list(c(missing(alpha), missing(beta), missing(gamma)),
         substitute(list(alpha, beta, gamma)), match.call(), sys.call(),
         alpha, beta, gamma, c(missing(alpha), missing(beta), missing(gamma)))
dots <- function(alpha = 7L, beta = alpha + 5L, ..., gamma = beta + 3L)
    list(c(missing(alpha), missing(beta), missing(gamma),
           missing(..1), missing(..2), missing(..4)),
         substitute(list(alpha, beta, ..., gamma)),
         match.call(), match.call(expand.dots = FALSE), sys.call(),
         alpha, beta, gamma, capture(list(...), missingArg),
         c(missing(alpha), missing(beta), missing(gamma)))
many <- function(...) {
    f <- function(...) dots(..., ...)
    list(matching(dots(...)), matching(f(...)),
         matching(dots(11L, ..., 13L)), matching(dots(..., gamma = 25L)),
         matching(dots(..., ...)), matching(dots(, ..., )),
         matching(dots(beta = 21L, ...)),
         matching(dots(..., alpha = 47L, beta = 23L)))
}
relay <- function(...) many(...)

makeCalls <- function(n) {
    vals <- alist(, 1L + 2L, alpha = 5L, be = 17L, gamma = 19L)
    grid <- expand.grid(rep(list(seq_along(vals)), n))
    lapply(seq_len(nrow(grid)), function(i) vals[unlist(grid[i, ])])
}
calls <- c(list(list()), makeCalls(1L), makeCalls(2L), makeCalls(3L))
stopifnot(length(calls) == 156L)

makeArglist <- function(x) {
    z <- list(x, foo = x, x, x, foo = x, list(x, x), NULL, a = NULL,
              "space name" = x, "ä" = x)
    a <- z
    x[1L] <- 9L
    z[[1L]][3L] <- 0L
    z[[6L]][[2L]][1L] <- 19L
    z[[5L]][2L] <- 30L
    list(z, x, a)
}

s3 <- function(x, y = 42L, z = y + 3L) UseMethod("s3")
s3.one <- function(x, y = 12L, z = y + 1L)
    list(c(missing(y), missing(z)), x, y, z, NextMethod())
s3.two <- function(x, y = 32L, z = y + 2L)
    list(c(missing(y), missing(z)), x, y, z)
useS3 <- function(x) list(s3(x), s3(x, , 15L), s3(x, 16L, ),
                          s3(x, z = 7L), s3(x, y = 3L))

loops <- function(lo, hi) {
    z <- list()
    for (i in lo:hi) {
        z[[length(z) + 1L]] <- i
        i <- NULL
    }
    a <- lapply(z, identity)
    for (i in seq_along(z)) a[[i]] <- list(i, a[[i]])
    for (i in seq_len(length(z))) z[[i]] <- i
    list(z, a)
}
withBinding <- function(lo, hi) {
    result <- list()
    makeActiveBinding("i", function(x) {
        if (missing(x)) return(tail(result, 1L))
        result[[length(result) + 1L]] <<- x
    }, environment())
    for (i in lo:hi) next
    result
}
trial <- function(fun) {
    vars <- list(c(1L, 2L), c(-2L, 6L), c(-3L, -5L),
                 c(.Machine$integer.max, .Machine$integer.max - 7L),
                 c(-.Machine$integer.max, -.Machine$integer.max + 9L),
                 c(-1, -1), c(1, 1), c(0, 0), c(4, 2), c(-10, -1),
                 c(-1.2, 2.5), c(1.5, 6), c(1.7, -1.3))
    lapply(vars, function(x) capture(fun(x[1L], x[2L])))
}

out <- list()
for (mode in c("eval", "compiled")) {
    if (mode == "compiled")
        for (sym in c("straight", "dots", "many", "relay", "makeArglist",
                      "s3", "s3.one", "s3.two", "useS3", "loops", "withBinding"))
            assign(sym, compiler::cmpfun(get(sym)))
    for (fn in c("straight", "dots", "many", "relay")) {
        for (i in seq_along(calls)) {
            expr <- as.call(c(list(as.name(fn)), calls[[i]]))
            tags <- names(calls[[i]])
            duplicate <- anyDuplicated(tags[nzchar(tags)]) > 0L
            invalid <- fn %in% c("straight", "dots") && duplicate
            answer <- capture(eval(expr), if (invalid) conflicts)
            if (invalid)
                stopifnot(identical(answer[[1L]][[1L]],
                                    c("simpleError", "error", "condition")))
            out[[paste(mode, fn, i)]] <- answer
        }
    }
    out[[paste(mode, "alias")]] <- capture(makeArglist(1:4))
    out[[paste(mode, "alist")]] <- capture(makeArglist(as.list(1:4)))
    obj <- structure(1L, class = c("one", "two"))
    out[[paste(mode, "method")]] <- capture(useS3(obj))
    out[[paste(mode, "loops")]] <- trial(loops)
    out[[paste(mode, "active")]] <- trial(withBinding)
    for (size in c(0L, 1L, 2L, 64L, 65L, 127L, 256L)) {
        vals <- if (size) paste0("p", seq_len(size))
        f <- function() NULL
        formals(f) <- setNames(as.list(seq_len(size)), vals)
        body(f) <- as.call(c(list(quote(list)), lapply(vals, as.name)))
        if (mode == "compiled") f <- compiler::cmpfun(f)
        args <- as.list(seq_len(size) * 3)
        if (size > 1L) args[seq(1L, size, 3L)] <- alist(x = )
        out[[paste(mode, "large", size)]] <- capture(do.call(f, args))
    }
}
stopifnot(length(out) == 1272L)
saveRDS(out, path, compress = FALSE, version = 3L)
