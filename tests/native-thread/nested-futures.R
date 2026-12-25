options(threads = 1L, warn = 2)
invisible(compiler::enableJIT(0L))

# Validate the predecessor before reserving a stream, in either caller.
invalid <- function() tryCatch(then(NULL, identity), error = conditionMessage)
set.seed(12L)
seed <- .Random.seed
stopifnot(identical(invalid(), "expected a live native thread future"),
          identical(.Random.seed, seed), identical(wait(background(invalid)), invalid()))

# At width one the children cannot start until their caller finishes.
# A supplied argument keeps its value. A closure sees the later binding.
spawn <- function() {
    x <- rep.int(1L, 4096L)
    f <- function() list(x, environment(f))
    a <- background(identity, x)
    b <- background(f)
    c <- background({ function() x })
    x[[1L]] <- 42L
    invisible(gc())
    list(a, b, c, environment())
}
for (fun in list(spawn, compiler::cmpfun(spawn))) {
    parent <- background(fun)
    handles <- wait(parent)
    stopifnot(thread_info(parent)[["promoted"]] == 0)
    rm(parent)
    invisible(gc())
    expected <- c(42L, rep.int(1L, 4095L))
    stopifnot(identical(wait(handles[[1L]]), rep.int(1L, 4096L)),
              identical(wait(handles[[2L]]), list(expected, handles[[4L]])))
    read <- wait(handles[[3L]])
    rm(handles)
    invisible(gc())
    stopifnot(identical(read(), expected))
}

# Only the continuation escapes. Preserve the predecessor and the
# worker's local reference object while both calls are still queued.
chain <- function(value) {
    e <- new.env(parent = emptyenv())
    e$self <- e
    first <- background(identity, value)
    then(first, function(x, ref, extra) list(x + extra, ref), e, extra = 2L)
}
leaf <- wait(background(chain, 40L))
invisible(gc())
out <- wait(leaf)
stopifnot(identical(out[[1L]], 42L), identical(out[[2L]]$self, out[[2L]]))
bad <- wait(background(then(background(stop("failed child")), identity)))
err <- tryCatch(wait(bad), error = identity)
stopifnot(inherits(err, "thread_dependency_error"),
          grepl("failed child", conditionMessage(err), fixed = TRUE))

# A second worker can read a published frame while the first still runs.
# Let the session collect during the overlap, then release both workers.
options(threads = 2L)
gate <- new.env(parent = emptyenv())
overlap <- function() {
    value <- rep.int(17L, 4096L)
    child <- background({
        old <- value
        gate$started <- TRUE
        while (is.null(gate$changed)) {}
        list(old, value)
    })
    gate$child <- child
    while (is.null(gate$release)) {}
    value <- 42L
    gate$changed <- TRUE
    child
}
parent <- background(overlap)
while (!resolved(parent) && (is.null(gate$child) || is.null(gate$started))) {
    if (!is.null(gate$child) && resolved(gate$child)) stop("child exited before release")
    thread_poll()
}
stopifnot(!resolved(parent), !resolved(gate$child),
          thread_info(parent)[["worker"]] != thread_info(gate$child)[["worker"]])
invisible(gc(full = FALSE))
invisible(gc())
gate$release <- TRUE
stopifnot(identical(wait(parent), gate$child),
          identical(wait(gate$child), list(rep.int(17L, 4096L), 42L)),
          thread_info(parent)[["promoted"]] == 0, thread_info(gate$child)[["promoted"]] == 0)

# Nested reservations come from the submitting invocation. Reverse the
# waits and vary the pool width without changing the caller's next draw.
submit <- function(i) {
    a <- background(runif(3L))
    b <- then(a, function(x) c(x, runif(2L)))
    list(b, runif(1L))
}
simulate <- function(width) {
    options(threads = width)
    set.seed(270L)
    jobs <- mtlapply(1:12, submit)
    list(lapply(rev(jobs), function(x) c(wait(x[[1L]]), x[[2L]])), runif(2L))
}
expected <- simulate(1L)
stopifnot(length(unique(expected[[1L]])) == 12L,
          identical(simulate(2L), expected), identical(simulate(5L), expected))

rm(list = ls())
invisible(gc())
thread_poll()
stopifnot(thread_info()$live_tasks == 0L)
cat("Worker submissions preserve call frames, dependencies and streams\n")
