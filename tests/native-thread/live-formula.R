options(threads = 3L, threads.direct = TRUE, warn = 2)
f <- function(i) {
    x <- i
    local <- y ~ x + z
    stopifnot(identical(environment(local), environment()),
              !isNamespace(environment(local)), isNamespace(asNamespace("stats")))
    local
}
z <- 5L
for (fun in list(f, compiler::cmpfun(f))) {
    forms <- mtlapply(1:6, fun)
    invisible(gc())
    z <- z + 1L
    result <- vapply(forms, function(x) eval(x[[3]], environment(x)), integer(1L))
    stopifnot(identical(result, 1:6 + z))
}
shared <- y ~ z
job <- background(function(x) x, shared)
stopifnot(identical(environment(wait(job)), globalenv()))

run <- function(n) {
    a <- matrix(seq_len(n), 2L)
    v <- factor(letters[1:2])
    list(apply(a, 1L, sum), apply(a, 2L, mean),
         forceAndCall(1L, function(x, y) x, n, stop("forced")),
         mapply(function(x, y, offset) as.integer(x) + y + offset, v, 1:4,
                MoreArgs = list(offset = 5L)),
         Map(`+`, 1:4, 4:1))
}
inputs <- c(4L, 6L, 8L, 10L)
for (fun in list(run, compiler::cmpfun(run)))
    stopifnot(identical(mtlapply(inputs, fun), lapply(inputs, run)))
stopifnot(thread_info()$snapshot_workers == 0L)
cat("Lexical formulas, namespaces, apply and forced calls passed\n")
