options(threads = 3L, warn = 2)
library(threadpolicy)
native <- getDLLRegisteredRoutines("threadpolicy")$.Call$native_uniform
draw <- function(i) c(.Call(native), runif(i %% 5L + 1L))
set.seed(51L)
job <- background(draw, 9L)
first <- wait(job)
set.seed(51L)
stopifnot(identical(first, wait(background(runif(7L)))))

# Use parallel's public jump as an independent reference for every
# element, including powers of two and both sides of each power.
reference <- function(n) {
    m <- rep(c(4294967087, 4294944443), each = 3L)
    word <- 1 + floor(runif(6L) * (m - 1))
    word[word >= 2^31] <- word[word >= 2^31] - 2^32
    word[word == -2^31] <- NA_integer_
    parent <- .Random.seed
    on.exit(assign(".Random.seed", parent, globalenv()))
    state <- c(10407L, as.integer(word))
    lapply(seq_len(n), function(i) {
        state <<- parallel::nextRNGStream(state)
        assign(".Random.seed", state, globalenv())
        runif(i %% 5L + 3L)
    })
}
n <- 33L

# A child holding exclusive access can reach the map's promise through
# a shared closure. Keep the draw on the caller even if ... was forwarded.
host_child <- function(i, y) {
    child <- background({
        value <- native_callback(function() y)
        wait(background(value))
    })
    list(wait(child), child)
}
promoted_child <- function(i, y) {
    child <- background({ invisible(parse(text = "1L")); y })
    list(wait(child), child)
}
forward <- function(x, f, ...) mtlapply(x, f, ...)
for (kind in c("Mersenne-Twister", "L'Ecuyer-CMRG")) {
    set.seed(47L, kind)
    invisible(runif(6L))
    expected <- runif(1L)
    after <- runif(2L)
    for (width in c(1L, 2L)) {
        options(threads = width)
        for (map in list(mtlapply, forward)) for (read in list(host_child, promoted_child)) {
            set.seed(47L, kind)
            answer <- map(1:2, read, y = runif(1L))
            stopifnot(identical(runif(2L), after))
            for (item in answer) {
                info <- thread_info(item[[2L]])
                stopifnot(identical(item[[1L]], expected))
                if (identical(read, host_child))
                    stopifnot(info[["host_calls"]] == 1, info[["promoted"]] == 0)
                else stopifnot(info[["promoted"]] == 1)
            }
        }
    }
}

# Switch to a serial map inside the first supplied argument. The second
# argument still draws from the outer caller while the serial input waits,
# including on a host callback or after promotion. A caught error must
# also restore the suspended serial input's stream.
change_width <- function(kind, route, fail) {
    old <- options(threads = 2L)
    on.exit(options(old))
    force(route) # An unforced shared promise could itself cause promotion.
    gate <- new.env(parent = emptyenv())
    gate$ready <- gate$open <- gate$done <- FALSE
    mtlapply(1:2, function(i, y, z) {
        if (i == 1L) {
            while (!gate$ready) {}
            return(y)
        }
        gate$ready <- TRUE
        while (!gate$open) {}
        tryCatch(switch(route,
                        worker = z,
                        host = native_callback(function() z),
                        promoted = { invisible(parse(text = "1L")); z }),
                 draw_error = function(e) e$value)
    }, y = {
        options(threads = 1L)
        mtlapply(1L, function(i) {
            set.seed(73L, kind)
            first <- runif(2L)
            gate$open <- TRUE
            wait(background({ while (!gate$done) {} }))
            c(first, runif(2L))
        })[[1L]]
    }, z = {
        gate$done <- TRUE
        value <- runif(2L)
        if (fail) stop(errorCondition("draw", class = "draw_error", value = value))
        value
    })
}
for (kind in c("Mersenne-Twister", "L'Ecuyer-CMRG")) {
    # The two maps reserve six caller draws each. The child reserves
    # six draws between the serial input's two calls to runif().
    set.seed(73L, kind)
    inner <- runif(10L)[c(1L, 2L, 9L, 10L)]
    set.seed(17L, kind)
    invisible(runif(12L))
    outer <- runif(2L)
    after <- runif(3L)
    for (route in c("worker", "host", "promoted")) for (fail in c(FALSE, TRUE)) {
        set.seed(17L, kind)
        stopifnot(identical(change_width(kind, route, fail), list(inner, outer)),
                  identical(runif(3L), after))
    }

    # The map reserves six draws. The requested argument then uses
    # the caller's generator, even during a width-one apply loop.
    set.seed(78L, kind)
    by_index <- reference(n)
    shared <- runif(2L)
    after <- runif(3L)
    draw_dot <- function(i, y) {
        first <- runif(1L)
        list(y, c(first, runif(i %% 5L + 2L)))
    }
    for (width in c(1L, 2L, 4L)) {
        options(threads = width)
        set.seed(78L, kind)
        actual <- mtlapply(seq_len(n), draw_dot, y = runif(2L))
        stopifnot(identical(actual, lapply(by_index, function(x) list(shared, x))),
                  identical(runif(3L), after))
    }

    # A nested map can first request an argument supplied to an outer
    # map. Each argument still draws from the caller of its own map.
    nested <- function(i, y) {
        set.seed(100L + i, kind)
        mtlapply(1:2, function(j, z) list(y, z, runif(j %% 5L + 3L)),
                 z = runif(2L))
    }
    expected <- lapply(1:2, function(i) {
        set.seed(100L + i, kind)
        draws <- reference(2L)
        z <- runif(2L)
        lapply(draws, function(x) list(shared, z, x))
    })
    for (compile in list(identity, compiler::cmpfun)) {
        run_nested <- compile(nested)
        for (width in c(1L, 2L, 5L)) {
            options(threads = width)
            set.seed(78L, kind)
            actual <- mtlapply(1:2, run_nested, y = runif(2L))
            stopifnot(identical(actual, expected), identical(runif(3L), after))
        }
    }

    set.seed(47L, kind)
    expected <- reference(n)
    more <- reference(n)
    after <- runif(3L)
    for (width in c(1L, 2L, 4L)) {
        options(threads = width)
        set.seed(47L, kind)
        stopifnot(identical(mtlapply(seq_len(n), draw), expected),
                  identical(mtlapply(seq_len(n), draw), more),
                  identical(runif(3L), after))
    }

    # An explicit seed is a request to reproduce ordinary R, including
    # when the automatic stream has already been used.
    reset <- function(i) {
        runif(i)
        set.seed(42L)
        list(RNGkind(), sample(letters, 10L), rnorm(2L))
    }
    expected <- lapply(1:6, reset)
    for (width in c(1L, 3L)) {
        options(threads = width)
        stopifnot(identical(mtlapply(1:6, reset), expected),
                  identical(wait(background(reset, 2L)), expected[[2L]]))
    }
}

# Waiting order, reseeding the caller and cancelling a job after
# submission do not change another computation's assigned stream.
submit <- function() {
    set.seed(93L)
    a <- background(runif(5L))
    b <- background(runif(5L))
    c <- then(a, function(x) runif(5L))
    set.seed(12L)
    list(wait(c), wait(b), wait(a), wait(b))
}
first <- submit()
stopifnot(identical(first, submit()), length(unique(first)) == 3L)
set.seed(93L)
invisible(mtlapply(integer(), identity))
skip <- background(repeat {})
invisible(cancel(skip))
stopifnot(identical(wait(background(runif(5L))), first[[2L]]))

# Packages select and restore generators with the ordinary three-argument
# RNGkind() interface. The saved second Box-Muller variate is per task.
change_kind <- function(i) {
    set.seed(i, "Mersenne-Twister", "Inversion", "Rejection")
    old <- RNGkind("L'Ecuyer-CMRG", "Box-Muller", "Rejection")
    z <- rnorm(1L)
    u <- runif(2L)
    z2 <- rnorm(1L)
    set.seed(i + 1L)
    draw <- rnorm(3L)
    kind <- do.call(RNGkind, as.list(old))
    sample_method <- suppressWarnings(RNGkind(sample.kind = "Rounding"))
    selected <- sample.int(23, 5L)
    RNGkind(sample.kind = "Rejection")
    list(old, kind, z, u, z2, draw, sample_method, selected, runif(2L))
}
expected <- lapply(1:16, change_kind)
for (width in c(1L, 2L, 4L)) {
    options(threads = width)
    caller <- RNGkind()
    stopifnot(identical(mtlapply(1:16, change_kind), expected),
              identical(wait(background(change_kind, 1L)), expected[[1L]]),
              identical(RNGkind(), caller))
}

# Code that explicitly saves and restores the global RNG uses the real
# binding. A plain read can still complete without taking the session.
rewind <- function() {
    saved <- .GlobalEnv$.Random.seed
    on.exit(.GlobalEnv$.Random.seed <- saved)
    first <- runif(4L)
    advanced <- !identical(saved, .GlobalEnv$.Random.seed)
    .GlobalEnv$.Random.seed <- saved
    c(advanced, identical(first, runif(4L)))
}
swap <- function(seed) {
    saved <- get(".Random.seed", globalenv())
    on.exit(assign(".Random.seed", saved, globalenv()))
    assign(".Random.seed", seed, globalenv())
    draw <- sample(256L, 4L, replace = TRUE)
    list(draw, .GlobalEnv$.Random.seed)
}
for (kind in c("Mersenne-Twister", "L'Ecuyer-CMRG")) {
    set.seed(123L, kind)
    private <- .Random.seed
    expected <- swap(private)
    set.seed(17L, kind)
    invisible(runif(6L))
    after <- .Random.seed
    set.seed(17L, kind)
    job <- background(.Random.seed)
    stopifnot(identical(wait(job), after), thread_info(job)[["exclusive"]] == 0)
    set.seed(17L, kind)
    stopifnot(identical(wait(background(swap, private)), expected),
              identical(.Random.seed, after))

    # With no prior seed read, the target of the inherited assignment
    # determines whether the draw belongs to the session or the worker.
    replace_seed <- local(function(seed) {
        .Random.seed <<- seed
        runif(2L)
    })
    assign_seed <- local(function(seed) {
        assign(".Random.seed", seed, inherits = TRUE)
        runif(2L)
    })
    set.seed(123L, kind)
    session <- runif(2L)
    advanced <- .Random.seed
    set.seed(17L, kind)
    worker <- wait(background(runif(2L)))
    for (fn in list(replace_seed, assign_seed)) {
        set.seed(17L, kind)
        job <- background(fn, private)
        stopifnot(identical(wait(job), session), identical(.Random.seed, advanced))
        frame <- environment(fn)
        frame$.Random.seed <- NULL
        set.seed(17L, kind)
        job <- background(fn, private)
        stopifnot(identical(wait(job), worker), identical(.Random.seed, after),
                  identical(frame$.Random.seed, private), thread_info(job)[["exclusive"]] == 0)
    }

    # Each package swaps in a different state, advances it, then restores
    # the caller's seed. No task leaves a change for its successor.
    states <- lapply(1:12, function(i) { set.seed(i, kind); .Random.seed })
    advances <- lapply(states, swap)
    set.seed(17L, kind)
    options(threads = 4L)
    stopifnot(identical(mtlapply(states, swap), advances), identical(.Random.seed, after))
    for (fn in list(rewind, compiler::cmpfun(rewind))) {
        stopifnot(identical(wait(background(fn())), c(TRUE, TRUE)))
        for (width in c(1L, 3L)) {
            options(threads = width)
            stopifnot(identical(mtlapply(1:6, function(i) fn()), rep(list(c(TRUE, TRUE)), 6L)))
        }
    }
}

# Errors in a serial map must restore the caller's generator, including
# the saved second normal from Box-Muller.
options(threads = 1L)
set.seed(71L, "Mersenne-Twister", "Box-Muller")
invisible(rnorm(1L))
invisible(runif(6L))
next_draw <- rnorm(3L)
set.seed(71L)
invisible(rnorm(1L))
failure <- tryCatch(mtlapply(1:2, function(i) {
    set.seed(i)
    rnorm(7L)
    stop("stop map")
}), error = conditionMessage)
stopifnot(identical(failure, "stop map"), identical(rnorm(3L), next_draw))

options(threads = 3L, threads.rng = "explicit")
state <- .Random.seed
after_error <- background({
    set.seed(11L)
    previous <- RNGkind()
    failure <- tryCatch(set.seed(16L, "L'Ecuyer-CMRG", "user-supplied"),
                        error = conditionMessage)
    list(is.character(failure), identical(previous, RNGkind()))
})
stopifnot(identical(wait(after_error), list(TRUE, TRUE)))
missing <- background(draw, 2L)
err <- tryCatch(wait(missing), error = identity)
stopifnot(inherits(err, "thread_error"), grepl("set.seed", conditionMessage(err)),
          thread_info(missing)[["native_calls"]] == 0,
          identical(state, .Random.seed))
retry <- function() {
    tryCatch(draw(2L), error = function(e) set.seed(11L))
    .Call("native_uniform", PACKAGE = "threadpolicy")
}
set.seed(11L)
expected <- runif(2L)
stopifnot(identical(wait(background(retry())), expected))

# R_unif_index and R_sample_kind must agree with each task's RNGkind,
# even if the caller is using the pre-3.6.0 sampling method.
sample_local <- function(i) {
    set.seed(i)
    sample.int(127L, 17L)
}
expected <- lapply(1:4, sample_local)
suppressWarnings(RNGkind(sample.kind = "Rounding"))
stopifnot(identical(mtlapply(1:4, sample_local), expected))

options(threads.rng = "unknown")
err <- tryCatch(background(1L), error = identity)
stopifnot(inherits(err, "error"), grepl("threads.rng", conditionMessage(err), fixed = TRUE))
cat("Independent task streams across widths, native draws and cleanup passed\n")
