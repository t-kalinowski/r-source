options(threads = 1L, warn = 2)
invisible(compiler::enableJIT(0L))

# Keep a private vector and a bytecode operand live while the only worker
# runs a queued child. Local GC in the child must also trace the caller.
compute <- function(x) {
    invisible(gc())
    tmp <- rep.int(7L, 65536L)
    invisible(gc())
    x + tmp[[1L]]
}
join <- function(i) {
    local <- rep.int(i, 65536L)
    child <- background(compute, i)
    answer <- local[[1L]] + wait(child)
    invisible(gc())
    list(answer, local, child)
}
for (fun in list(join, compiler::cmpfun(join))) {
    parent <- background(fun, 19L)
    result <- wait(parent)
    child <- result[[3L]]
    stopifnot(identical(result, list(45L, rep.int(19L, 65536L), child)),
              identical(wait(child), 26L), thread_info(child)[["collections"]] >= 2L,
              thread_info(parent)[["worker"]] == thread_info(child)[["worker"]],
              thread_info()$workers == 1L, thread_info(parent)[["promoted"]] == 0)
}

# A continuation cannot run until its predecessor has been published.
# Keep only the leaf handle. A wait must make progress through the chain.
parent <- background({
    leaf <- then(then(background(39L), `+`, 2L), `+`, 1L)
    wait(leaf)
})
stopifnot(identical(wait(parent), 42L))
parent <- background({
    a <- background(invisible, 17L)
    b <- background(25L)
    i <- wait_any(list(a, b, a))
    list(i, withVisible(wait(a)), wait(b), wait_any(list(b, a)))
})
answer <- wait(parent)
stopifnot(answer[[1L]] %in% 1:2, identical(answer[[2L]], withVisible(invisible(17L))),
          identical(answer[[3L]], 25L), answer[[4L]] == 3 - answer[[1L]])

# While wait_any runs its own child, a different job can finish first.
# Publish that cancellation before letting the child return.
gate <- new.env(parent = emptyenv())
parent <- background({
    while (is.null(gate$other)) {}
    child <- background({
        gate$active <- TRUE
        while (is.null(gate$release)) {}
        42L
    })
    i <- wait_any(list(child, gate$other))
    list(i, wait(child))
})
gate$other <- background(stop("queued job ran"))
while (is.null(gate$active) && !resolved(parent)) thread_poll()
stopifnot(!resolved(parent), thread_info(parent)[["waiting"]] == 1,
          cancel(gate$other), wait_any(list(gate$other)) == 1,
          thread_status(gate$other) == "cancelled", !resolved(parent))
gate$release <- TRUE
stopifnot(identical(wait(parent), list(2, 42L)))

# A recursive call has its own interpreter, generator and error boundary.
tree <- function(n) {
    first <- runif(1L)
    child <- if (n > 0L) wait(background(tree, n - 1L))
    c(first, child, runif(1L))
}
run <- function(width) {
    options(threads = width)
    set.seed(123L)
    wait(background(tree, 10L))
}
expected <- run(1L)
stopifnot(length(unique(expected)) == 22L, identical(run(2L), expected),
          identical(run(5L), expected))

# Put a child on a different worker before attempting the join. The
# session can collect and cancel the waiter without cancelling that child.
options(threads = 2L)
gate <- new.env(parent = emptyenv())
parent <- background({
    child <- background({
        gate$active <- TRUE
        while (is.null(gate$release)) {}
        42L
    })
    gate$child <- child
    while (is.null(gate$active)) {}
    wait(child)
})
while (!resolved(parent) && !thread_info(parent)[["waiting"]]) thread_poll()
stopifnot(!resolved(parent), !resolved(gate$child))
invisible(gc())
stopifnot(cancel(parent), inherits(tryCatch(wait(parent), error = identity), "thread_cancelled"),
          !resolved(gate$child))
gate$release <- TRUE
stopifnot(identical(wait(gate$child), 42L))

# At width one, cancellation wakes the parked caller. Its child keeps
# running on the same worker and yields so the caller can unwind.
options(threads = 1L)
gate <- new.env(parent = emptyenv())
parent <- background({
    gate$child <- background({
        gate$active <- TRUE
        while (is.null(gate$finish)) {}
        42L
    })
    wait(gate$child)
})
while (is.null(gate$active) && !resolved(parent)) thread_poll()
stopifnot(!resolved(parent), thread_info(parent)[["waiting"]] == 1)
invisible(gc())
stopifnot(cancel(parent), inherits(tryCatch(wait(parent), error = identity), "thread_cancelled"),
          !resolved(gate$child))
gate$finish <- TRUE
stopifnot(identical(wait(gate$child), 42L),
          identical(wait(background(42L)), 42L))

# A parent and a sibling can share the only worker, or start on
# separate workers before the pool shrinks to one slot.
handoff <- function(width, owner) {
    gate <- new.env(parent = emptyenv())
    join <- function(gate) {
        while (is.null(gate$signal)) {}
        wait_any(list(gate$signal))
        gate$again <- TRUE
        if (width == 2L)
            stopifnot(identical(wait_any(list(gate$child, gate$child)), 1))
        wait(gate$child)
    }
    inspect <- function(gate) {
        while (is.null(gate$inspect)) {}
        thread_status(gate$child)
    }
    start <- function(fun, worker) {
        options(threads = worker)
        job <- background(fun, gate)
        while (thread_status(job) == "queued") thread_poll()
        stopifnot(thread_info(job)[["worker"]] == worker)
        job
    }
    if (owner == 2L) sibling <- start(inspect, 1L)
    parent <- start(join, owner)
    if (width == 2L && owner == 1L) sibling <- start(inspect, 2L)
    gate$signal <- then(parent, identity)
    while (!resolved(parent) && !thread_info(parent)[["waiting"]]) thread_poll()
    stopifnot(!resolved(parent))
    if (width == 1L) sibling <- start(inspect, 1L)

    # The sibling must yield for the parent to resume. When the parent
    # parks again, its requested child gets the slot before the sibling.
    options(threads = 1L)
    invisible(thread_event_fd())
    invisible(gc())
    gate$child <- background(42L)
    stopifnot(thread_status(gate$child) == "queued", cancel(gate$signal))
    while (!resolved(parent) &&
           (is.null(gate$again) || !thread_info(parent)[["waiting"]])) thread_poll()
    gate$inspect <- TRUE
    observed <- wait(sibling)
    value <- wait(parent)
    stopifnot(observed != "queued", identical(value, 42L),
              thread_info(gate$child)[["worker"]] == 1)
}
handoff(1L, 1L)
handoff(2L, 1L)
handoff(2L, 2L)

# Both jobs can park, including when the later job is the caller's child.
gate <- new.env(parent = emptyenv())
gate$parent <- background({
    while (is.null(gate$parent)) {}
    gate$child <- background(wait(gate$parent))
    wait(gate$child)
})
while (is.null(gate$child) && !resolved(gate$parent)) thread_poll()
while (!resolved(gate$child) && !thread_info(gate$child)[["waiting"]]) thread_poll()
stopifnot(thread_info(gate$parent)[["waiting"]] == 1,
          thread_info(gate$child)[["waiting"]] == 1,
          identical(wait(background(7L)), 7L), cancel(gate$child),
          inherits(tryCatch(wait(gate$parent), error = identity), "thread_cancelled"))
rm(list = ls())
invisible(gc())
thread_poll()
stopifnot(thread_info()$pending == 0L, thread_info()$live_tasks == 0L)
cat("Nested waits make progress without borrowing extra pool slots\n")
