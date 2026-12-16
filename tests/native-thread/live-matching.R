options(threads.direct = TRUE, threads = 3L, warn = 2)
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
