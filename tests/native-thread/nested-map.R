options(threads = 1L, warn = 2)
invisible(compiler::enableJIT(0L))

# A map inside a future must make progress even with the only slot in use.
# An unused argument stays lazy on both empty and nonempty inputs.
inner <- function(x) {
    count <- 0L
    answer <- mtlapply(x, function(i, unused) list(i, count),
                       unused = { count <- count + 1L })
    list(answer, count)
}
for (fun in list(inner, compiler::cmpfun(inner))) {
    for (x in list(list(), list(a = 1L, b = NULL, c = 3L))) {
        job <- background(fun, x)
        expected <- list(lapply(x, function(i) list(i, 0L)), 0L)
        stopifnot(identical(wait(job), expected), identical(inner(x), expected),
                  thread_info(job)[["exclusive"]] == 0)
    }
}
stopifnot(thread_info()$workers == 1L)

# The unforced argument keeps the apply loop's frame in the closure
# submitted to the child. Later indices must still be independent.
capture <- function(i, unused) wait(background(i + 1L))
for (fun in list(capture, compiler::cmpfun(capture))) {
    stopifnot(identical(wait(background(lapply(1:4, fun, unused = stop("unused")))),
                        as.list(2:5)),
              identical(wait(background(mtlapply(1:4, fun, unused = stop("unused")))),
                        as.list(2:5)),
              identical(wait(background(vapply(1:4, fun, 0L, unused = stop("unused")))),
                        2:5))
    options(threads = 2L)
    stopifnot(identical(mtlapply(1:4, fun, unused = stop("unused")), as.list(2:5)))
    options(threads = 1L)
}

# Publishing a frame before reading a supplied argument must preserve
# both the caller's generator and its ability to wait for a new child.
published <- function(i, y) {
    wait(background(i))
    y
}
inside <- function(fun) {
    count <- 0L
    answer <- mtlapply(1:3, fun, y = {
        count <- count + 1L
        draw <- runif(2L)
        stopifnot(identical(wait(background(47L)), 47L))
        draw
    })
    list(answer, count, runif(3L))
}
reference <- function() {
    invisible(runif(6L))
    draw <- runif(2L)
    invisible(runif(6L))
    list(rep(list(draw), 3L), 1L, runif(3L))
}
for (kind in c("Mersenne-Twister", "L'Ecuyer-CMRG")) {
    set.seed(37L, kind)
    expected <- wait(background(reference))
    for (width in c(1L, 2L)) for (compile in list(identity, compiler::cmpfun)) {
        options(threads = width)
        set.seed(37L, kind)
        job <- background(inside, compile(published))
        stopifnot(identical(wait(job), expected), thread_info(job)[["exclusive"]] == 0)
    }
}

# A restarted argument can wait again after a caught error and can
# change to exclusive execution before returning its result.
retry <- function() {
    n <- 0L
    answer <- mtlapply(1:2, function(i, y) {
        wait(background(i))
        tryCatch(y, argument_error = conditionMessage)
    }, y = {
        n <- n + 1L
        if (n == 1L) stop(errorCondition("retry", class = "argument_error"))
        value <- wait(background(47L))
        invisible(parse(text = "0L"))
        value
    })
    list(answer, n)
}
job <- background(suppressWarnings(retry()))
stopifnot(identical(wait(job), list(list("retry", 47L), 2L)),
          thread_info(job)[["promoted"]] == 1)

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

# The native callback borrows the worker's interpreter. A shared write
# inside it must restore the current item's stream before the next draw.
library(threadpolicy)
state <- new.env(parent = emptyenv())
draw <- function(host) {
    inner <- function() mtlapply(1:4, function(i) {
        first <- runif(1L)
        state$index <- i
        c(first, runif(1L))
    })
    values <- if (host) native_callback(inner) else inner()
    list(values, runif(1L))
}
set.seed(94L)
expected <- wait(background(draw, FALSE))
set.seed(94L)
job <- background(draw, TRUE)
stopifnot(identical(wait(job), expected), thread_info(job)[["host_calls"]] == 1,
          thread_info(job)[["promoted"]] == 0, state$index == 4L)

# Cancel after the inner generator has been allocated, then reuse the slot.
options(threads = 1L)
job <- background(mtlapply(1:2, function(i) {
    state$started <- runif(1L)
    repeat {}
}))
while (is.null(state$started) && !resolved(job)) thread_poll()
stopifnot(cancel(job), inherits(tryCatch(wait(job), error = identity), "thread_cancelled"))
set.seed(94L)
stopifnot(identical(wait(background(draw, FALSE)), expected))

# Explicit mode still requires a seed in each inner position.
options(threads = 4L, threads.rng = "explicit")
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
