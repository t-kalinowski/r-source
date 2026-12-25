options(threads = 1L, warn = 2)
invisible(compiler::enableJIT(0L))

# A map inside a future must make progress even with the only slot in use.
# The argument is forced once, before the first item, even for an empty map.
inner <- function(x) {
    count <- 0L
    answer <- mtlapply(x, function(i, unused) list(i, count),
                       unused = { count <- count + 1L })
    list(answer, count)
}
for (fun in list(inner, compiler::cmpfun(inner))) {
    for (x in list(list(), list(a = 1L, b = NULL, c = 3L))) {
        job <- background(fun, x)
        stopifnot(identical(wait(job), inner(x)), thread_info(job)[["exclusive"]] == 0)
    }
}
stopifnot(thread_info()$workers == 1L)

# Each inner map owns its index and streams. Compare three levels against
# width one, including the draws after an error caught by the outer item.
outer <- function(i) {
    first <- runif(1L)
    values <- mtlapply(c(left = 3L, right = 7L), function(j)
        mtlapply(1:4, function(k) list(i, j, k, runif(k))))
    failed <- tryCatch(mtlapply(1:2, function(j) {
        runif(j)
        stop("stop inner map")
    }), error = conditionMessage)
    list(first, values, failed, runif(2L))
}
run <- function(width, fun) {
    options(threads = width)
    set.seed(74L)
    answer <- mtlapply(1:17, fun)
    list(answer, runif(3L))
}
for (fun in list(outer, compiler::cmpfun(outer))) {
    expected <- run(1L, fun)
    stopifnot(identical(expected[[1L]][[1L]][[3L]], "stop inner map"))
    for (width in c(2L, 4L))
        stopifnot(identical(run(width, fun), expected))
}

# Explicit mode still requires a seed in each inner position.
options(threads.rng = "explicit")
seeded <- function(i) {
    set.seed(i)
    mtlapply(1:3, function(j) { set.seed(i + j); runif(1L) })
}
stopifnot(identical(mtlapply(1:8, seeded), lapply(1:8, seeded)))
problem <- tryCatch(wait(background({
    set.seed(2L)
    mtlapply(1:2, function(j) runif(1L))
})), error = identity)
stopifnot(inherits(problem, "thread_error"), grepl("set.seed", conditionMessage(problem)))
cat("Nested maps preserve outer positions, arguments and streams\n")
