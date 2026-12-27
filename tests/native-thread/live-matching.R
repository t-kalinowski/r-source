options(threads = 3L, warn = 2)

# Positional calls can omit defaults explicitly or leave them trailing.
# Named arguments match first, and positional matching stops at dots.
arguments <- function(i) {
    f <- function(x, y = x + 1L, z = 7L)
        list(x, y, z, missing(y), missing(z))
    g <- function(x, ..., z = 7L) list(x, list(...), z)
    list(f(i), f(i, , 9L), f(i, 2L, ), f(i, x = 4L), f(i, z = 9L),
         g(i), g(i, 2L, 3L, z = 9L))
}
expected <- list(list(1L, 2L, 7L, TRUE, TRUE), list(1L, 2L, 9L, TRUE, FALSE),
                 list(1L, 2L, 7L, FALSE, TRUE), list(4L, 1L, 7L, FALSE, TRUE),
                 list(1L, 2L, 9L, TRUE, FALSE), list(1L, list(), 7L),
                 list(1L, list(2L, 3L), 9L))
for (fn in list(arguments, compiler::cmpfun(arguments))) {
    stopifnot(identical(fn(1L), expected),
              identical(mtlapply(rep(1L, 6L), fn), rep(list(expected), 6L)))
}

# Formatting an unused argument should not force it through forwarded dots.
details <- function(e) list(class(e), conditionMessage(e), call = conditionCall(e))
forced <- FALSE
touch <- function(x) {
    forced <<- TRUE
    x
}
forward <- function(i, ...) {
    relay <- function(...) identity(i, ...)
    tryCatch(relay(...), error = details)
}
expected <- tryCatch(identity(1L, extra = touch(1L), `other name` = touch(2L)),
                     error = details)
expected$call <- quote(identity(i, ...))
options(threads = 1L)
for (fn in list(forward, compiler::cmpfun(forward))) {
    for (map in list(lapply, mtlapply)) {
        result <- map(1:6, fn, extra = touch(1L), `other name` = touch(2L))
        stopifnot(!forced, identical(result, rep(list(expected), 6L)))
    }
}
options(threads = 3L)

select <- function(type = c("pearson", "spearman", "kendall")) {
    type <- match.arg(type)
    switch(type, pearson = 1L, spearman = , kendall = 2L, stop("unselected"))
}
check <- function(x) {
    stopifnot(is.atomic(x), !anyNA(x))
    list(select(), select("spear"), pmatch(c("a", "b"), c("aa", "cc", "bb")),
         anyNA(list(x, list(NA)), recursive = TRUE),
         identical(x, 1:4), identical(function(x) x, function(x) x),
         identical(function(x) x + 1L, function(x) x + 2L),
         identical(new.env(), new.env()),
         formals(select), body(select), formals("select"))
}
for (fn in list(check, compiler::cmpfun(check))) {
    inputs <- rep(list(1:4, as.double(1:4), letters[1:3]), 4L)
    stopifnot(identical(mtlapply(inputs, fn), lapply(inputs, fn)))
}
choose <- function(x, ...) switch(x, ...)
stopifnot(identical(wait(background(choose("right", left = stop("unused"), right = 3L))), 3L))

# A returned syntax tree remains protected by copy-on-modify.
change <- function(f) {
    args <- formals(f)
    args[[1L]] <- quote(changed)
    b <- body(f)
    b[[2L]] <- quote(changed)
    list(args, b)
}
before <- list(formals(select), body(select))
stopifnot(identical(wait(background(change, select)), change(select)),
          identical(before, list(formals(select), body(select))))

# Compare distinct session handles without leaking either raw address.
a <- background(identity, 1L)
b <- background(identity, 1L)
stopifnot(identical(wait(background(identical(a, a))), TRUE),
          identical(wait(background(identical(a, b))), FALSE),
          identical(wait(background(identical(a, b, extptr.as.ref = TRUE))), FALSE))
ambiguous <- function() tryCatch(switch("bad", 1L, 2L), error = conditionMessage)
stopifnot(grepl("duplicate", wait(background(ambiguous)), fixed = TRUE))
cat("Argument matching, branch selection and function inspection passed\n")
