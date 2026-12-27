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

# Assigning the next index can itself publish the apply frame. The
# active setter restores an ordinary binding before exposing the frame.
publish_index <- function(item, box) {
    frame <- parent.frame()
    if (item == 1L) {
        rm("i", envir = frame)
        makeActiveBinding("i", function(value) {
            rm("i", envir = frame)
            assign("i", value, envir = frame)
            box$published <- frame
        }, frame)
    }
    item
}
for (fun in list(publish_index, compiler::cmpfun(publish_index))) {
    for (apply_fun in list(lapply, mtlapply)) {
        box <- new.env(parent = emptyenv())
        stopifnot(identical(wait(background(apply_fun(1:3, fun, box))), as.list(1:3)),
                  identical(box$published$i, 3L))
    }
}

# Publishing a frame before reading a supplied argument must preserve
# both the caller's generator and its ability to wait for a new child.
published <- function(i, y) {
    wait(background(i))
    y
}
child_first <- function(i, y) wait(background(y))
inside <- function(fun, map) {
    count <- 0L
    answer <- map(1:3, fun, y = {
        count <- count + 1L
        draw <- runif(2L)
        stopifnot(identical(wait(background(47L)), 47L))
        draw
    })
    list(answer, count, runif(3L))
}
forward <- function(x, fun, ...) mtlapply(x, fun, ...)
named <- function(x, fun, y) mtlapply(x, fun, y = y)
relay <- function(x, fun, y) named(x, fun, y = y)
position <- function(x, fun, ...) mtlapply(x, fun, y = ..1)
second_position <- function(x, fun, ...) {
    take <- function(...) mtlapply(x, fun, y = ..2)
    take(stop("unused"), ...)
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
        maps <- list(mtlapply, forward, compile(named), compile(relay),
                     compile(position), compile(second_position))
        for (map in maps) for (read in list(published, child_first)) {
            set.seed(37L, kind)
            job <- background(inside, compile(read), map)
            stopifnot(identical(wait(job), expected), thread_info(job)[["exclusive"]] == 0)
        }
    }
}

# The end of a chain can belong to an outer map. Its caller still
# supplies the value and advances its own stream.
options(threads = 2L)
set.seed(51L)
invisible(runif(6L))
expected <- runif(1L)
set.seed(51L)
answer <- mtlapply(1L, function(i, y) relay(1L, child_first, y), y = runif(1L))
stopifnot(identical(answer, list(list(expected))))

# An exclusive child cannot resume a different worker to force its
# argument. The owner can still force it, and a deferred wrapper can
# then read the cached value.
options(threads = 1L)
for (index in 1:2) {
    job <- background(mtlapply(index, function(i, ...) {
        capture <- function(y) function() y
        value <- capture(...)
        read <- if (i == 1L) function() { invisible(parse(text = "1L")); value() }
                else function() threadpolicy::native_callback(value)
        first <- tryCatch(wait(background(read)), error = conditionMessage)
        list(first, ..1, wait(background(read)))
    }, 47L))
    stopifnot(identical(wait(job), list(list(
        "cannot force a map argument on another worker with exclusive access", 47L, 47L))))
}

# The owner may itself hold exclusive access. A child that starts after
# the map returns can force the captured argument as an ordinary promise.
stopifnot(identical(wait(background(mtlapply(1L, function(i, y) {
    invisible(parse(text = "1L"))
    y
}, y = 47L))), list(47L)))
later <- wait(background(mtlapply(1L, function(i, y)
    background({ invisible(parse(text = "1L")); y }), y = 47L)))[[1L]]
stopifnot(identical(wait(later), 47L))

# Distinct copies of ... forwarded by a worker refer to one promise.
twice <- function(...) mtlapply(1L, function(i, x, y) {
    first <- background(x)
    second <- background(y)
    list(wait(first), wait(second))
}, ..., ...)
for (width in c(1L, 2L)) {
    options(threads = width)
    job <- background({
        n <- 0L
        answer <- twice({ n <- n + 1L; wait(background(47L)) })
        list(answer, n)
    })
    stopifnot(identical(wait(job), list(list(list(47L, 47L)), 1L)),
              thread_info(job)[["exclusive"]] == 0)
}

# A promise already in progress when the map starts is recursive, even
# when a child reads it through a wrapper or a named formal.
recursive <- function(map, read) {
    state <- new.env(parent = emptyenv())
    outer <- function(i, ...) {
        state$run <- function() map(1L, read, ...)
        wait(background(i))
        ..1
    }
    tryCatch(map(1L, outer, state$run()), error = identity)
}
direct <- function(i, y) y
recursive_default <- function(map, read) {
    f <- function(arg = map(1L, read, y = arg)) arg
    tryCatch(f(), error = identity)
}
recursive_chain <- function(map, read) {
    pass <- function(x) map(1L, read, y = x)
    f <- function(arg = pass(arg)) arg
    tryCatch(f(), error = identity)
}
for (case in list(recursive, recursive_default, recursive_chain)) {
    expected <- case(lapply, direct)
    stopifnot(inherits(expected, "error"))
    for (read in list(direct, child_first)) {
        actual <- wait(background(case, mtlapply, read))
        stopifnot(inherits(actual, "error"),
                  identical(conditionMessage(actual), conditionMessage(expected)))
    }
}

# A second child can encounter a cycle of unforced defaults while
# the owner is evaluating an unrelated argument. Let R report it.
cycle <- function(x = y, y = x) x
expected <- tryCatch(cycle(), error = conditionMessage)
job <- background({
    state <- new.env(parent = emptyenv())
    run <- function(value, x = y, y = x) {
        mtlapply(1L, function(i, first, second) {
            state$read <- function() second
            wait(background(first))
        }, first = value, second = x)
    }
    run(tryCatch(wait(background(state$read())), error = conditionMessage))
})
stopifnot(identical(wait(job), list(expected)),
          thread_info(job)[["exclusive"]] == 0)

# Whether the frame becomes shared before the first force or during it,
# both readers of a forwarded argument must see one evaluation. The
# marker needs the reader's slot, so the second request arrives first.
duplicate <- function(map, publish) {
    state <- new.env(parent = emptyenv())
    state$calls <- 0L
    read <- function(i, x, y) {
        state$read <- function() y
        if (publish) wait(background(i))
        list(x, wait(state$child))
    }
    answer <- map(read, {
        state$calls <- state$calls + 1L
        state$child <- background(state$read())
        marker <- background({
            for (j in 1:16) state$progress <- j
            0L
        })
        while (!resolved(marker)) {}
        stopifnot(identical(state$progress, 16L))
        47L
    })
    list(answer, state$calls)
}
copies <- function(read, ...) mtlapply(1L, read, ..., ...)
pair <- function(read, arg) mtlapply(1L, read, x = arg, y = arg)
separate <- function(read, left, right) mtlapply(1L, read, x = left, y = right)
converge <- function(read, arg) separate(read, arg, arg)
element <- function(read, ...) mtlapply(1L, read, x = ..1, y = ..1)
maps <- list(copies, pair, compiler::cmpfun(pair), converge, compiler::cmpfun(converge),
             element, compiler::cmpfun(element))
for (map in maps) for (publish in c(FALSE, TRUE)) {
    job <- background(duplicate, map, publish)
    stopifnot(identical(wait(job), list(list(list(47L, 47L)), 1L)),
              thread_info(job)[["exclusive"]] == 0)
}

# In the serial session the child still asks its caller for ..1.
options(threads = 1L)
stopifnot(identical(duplicate(element, TRUE), list(list(list(47L, 47L)), 1L)))
options(threads = 2L)

# Both readers are parked before the first force. Rebinding arg makes
# the second lookup independent, even across a collection.
rebind <- function(chain) {
    state <- new.env(parent = emptyenv())
    state$ready <- FALSE
    run <- function(arg) {
        state$replace <- function() arg <<- 71L
        read <- function(i, x, y) {
            first <- background(x)
            state$second <- background(y)
            marker <- background({ state$ready <- TRUE; TRUE })
            while (!state$ready) {}
            wait(first)
        }
        if (chain) separate(read, arg, arg)
        else mtlapply(1L, read, x = arg, y = arg)
    }
    run({
        state$replace()
        invisible(gc())
        wait(state$second)
    })
}
for (chain in c(FALSE, TRUE)) {
    job <- background(rebind, chain)
    stopifnot(identical(wait(job), list(71L)),
              thread_info(job)[["exclusive"]] == 0)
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

# A first attempt that publishes its own frame can be retried by
# the next input. Keep the second wait on the worker's ordinary path.
job <- background({
    state <- new.env(parent = emptyenv())
    n <- 0L
    answer <- suppressWarnings(mtlapply(1:2, function(i, y) {
        state$read <- function() y
        tryCatch(y, error = conditionMessage)
    }, y = {
        n <- n + 1L
        if (n == 1L) {
            wait(background(0L))
            stop("first")
        }
        wait(background(47L))
    }))
    list(answer, n)
})
stopifnot(identical(wait(job), list(list("first", 47L), 2L)),
          thread_info(job)[["exclusive"]] == 0)

# A worker waiting for the outer caller's argument can still supply an
# independent argument of its own. Neither side can occupy a worker slot
# while the other evaluates an argument or waits for another child.
options(threads = 2L)
gate <- new.env(parent = emptyenv())
outer_read <- function(i, y, w) {
    mtlapply(1L, function(j, z) {
        gate$peek <- function() z
        y
    }, z = {
        invisible(gc())
        w
    })
}
for (read in list(outer_read, compiler::cmpfun(outer_read)))
    stopifnot(identical(mtlapply(1L, read, y = wait(background(gate$peek())),
                                 w = wait(background(47L))),
                        list(list(47L))))

# The first reader can be a sibling input of the outer map. Find the
# owner of z through the shared closure, even with no outer arguments.
for (compile in list(identity, compiler::cmpfun)) {
    gate <- new.env(parent = emptyenv())
    item <- compile(function(i) {
        if (i == 1L) return(mtlapply(1L, function(j, z) {
            gate$peek <- function() z
            while (is.null(gate$other)) {}
            wait(background({
                while (is.null(gate$done)) {}
                1L
            }))
        }, z = wait(background(42L))))
        gate$other <- TRUE
        while (is.null(gate$peek)) {}
        value <- tryCatch(gate$peek(), error = conditionMessage)
        gate$done <- TRUE
        value
    })
    stopifnot(identical(mtlapply(1:2, item), list(list(1L), 42L)))
}

# A worker can create a condition with a private payload. The child
# receives the same condition, including its classes and payload.
job <- background(mtlapply(1L, function(i, y) {
    wait(background(tryCatch(y, argument_error = function(e) e$payload)))
}, y = {
    invisible(wait(background(47L)))
    stop(errorCondition("worker argument", class = "argument_error",
                        payload = rep.int(47L, 1024L)))
}))
stopifnot(identical(wait(job), list(rep.int(47L, 1024L))))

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

options(threads = 1L)
# The marker cannot start until the child parks for y. Cancel the child
# with all workers paused. Polling its status must leave y untouched.
gate <- new.env(parent = emptyenv())
answer <- mtlapply(1L, function(i, y) {
    child <- background(y)
    marker <- background({ gate$ready <- TRUE; TRUE })
    while (is.null(gate$ready)) {}
    native_callback(function() {
        stopifnot(cancel(child))
        resolved(child)
    })
    stopifnot(inherits(tryCatch(wait(child), error = identity), "thread_cancelled"))
    wait(marker)
}, y = { gate$forced <- TRUE; 47L })
stopifnot(identical(answer, list(TRUE)), is.null(gate$forced))

# Cancelling the caller during evaluation interrupts just the active
# request. A separately retained child still receives its own argument.
gate <- new.env(parent = emptyenv())
job <- background(mtlapply(1L, function(i, y, z) {
    gate$first <- background(y)
    gate$other <- background(z)
    wait(gate$first)
}, y = { gate$started <- TRUE; repeat {} }, z = 47L))
while (is.null(gate$started) && !resolved(job)) thread_poll()
stopifnot(cancel(job), inherits(tryCatch(wait(job), error = identity), "thread_cancelled"))
first <- tryCatch(wait(gate$first), error = identity)
stopifnot(inherits(first, "thread_error"), identical(wait(gate$other), 47L),
          identical(conditionMessage(first), "map argument evaluation was interrupted"))

# Cancel after the inner generator has been allocated, then reuse the slot.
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
