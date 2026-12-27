options(threads = 3L, warn = 2)

# Both map inputs reach the force before a new future exists. The
# caller can wait on that future even when both workers ask for y.
options(threads = 2L)
for (compile in list(identity, compiler::cmpfun)) {
    problem <- errorCondition("failed argument", class = "dot_error")
    catch <- compile(function(i, y) tryCatch(y, dot_error = identity))
    stopifnot(identical(mtlapply(1L, catch, y = stop(problem)),
                        lapply(1L, catch, y = stop(problem))))

    gate <- new.env(parent = emptyenv())
    gate$one <- gate$two <- FALSE
    read <- compile(function(i, y) {
        if (i == 1L) gate$one <- TRUE else gate$two <- TRUE
        while (!gate$one || !gate$two) {}
        list(i, y, y)
    })
    count <- 0L
    value <- new.env(parent = emptyenv())
    answer <- mtlapply(1:2, read, y = {
        stopifnot(gate$one, gate$two, thread_info()$pending == 1L)
        count <- count + 1L
        wait(background({ invisible(gc()); value }))
    })
    stopifnot(count == 1L, identical(answer, list(list(1L, value, value),
                                                 list(2L, value, value))))

    # Submitting a child shares FUN's frame, including the promise
    # forwarding y. Its first use must still release this runner's slot.
    after_child <- compile(function(i, y) {
        child <- background(i + 1L)
        c(wait(child), y)
    })
    grouped <- compile(function(i, ...) {
        read <- function(y) {
            j <- wait(background(i + 1L))
            unname(unlist(mget(c("j", "y"), environment())))
        }
        read(...)
    })
    for (fun in list(after_child, grouped)) {
        count <- 0L
        answer <- mtlapply(1:4, fun, y = {
            count <- count + 1L
            wait(background(42L))
        })
        stopifnot(count == 1L, identical(answer, lapply(2:5, c, 42L)))
    }
}

# One input's force of a forwarded argument must not make it look
# missing to another input. The third argument really is missing.
for (compile in list(identity, compiler::cmpfun)) {
    gate <- new.env(parent = emptyenv())
    gate$started <- gate$checked <- FALSE
    inspect <- compile(function(i, y, z) {
        if (i == 1L) return(y)
        while (!gate$started) {}
        flags <- c(missing(y), missing(z))
        gate$checked <- TRUE
        flags
    })
    forward <- function(x, z) mtlapply(1:2, inspect, x, z)
    run <- function(value) forward(value)
    answer <- run({
        gate$started <- TRUE
        while (!gate$checked) thread_poll()
        42L
    })
    stopifnot(identical(answer, list(42L, c(FALSE, TRUE))))
}

# Now let the session inspect a worker's frame. Only the worker
# sees recursion. A cycle in the defaults still counts as missing.
gate <- new.env(parent = emptyenv())
gate$checked <- FALSE
check <- function(y) missing(y)
reentrant <- function(a = b, b = a) {
    frame <- NULL
    forward <- function(x) {
        frame <<- environment()
        c(check(x), x, check(x))
    }
    run <- function(value) forward(value)
    flags <- run({
        gate$frame <- frame
        while (!gate$checked) {}
        evalq(check(x), frame)
    })
    c(flags, check(a), check(b))
}
job <- background(reentrant)
while (is.null(gate$frame)) thread_poll()
flag <- evalq(check(x), gate$frame)
gate$checked <- TRUE
stopifnot(!flag, identical(wait(job), c(FALSE, TRUE, FALSE, TRUE, TRUE)))

# The session can serve a second input's argument while the first is
# waiting, polling or running another map. Both inputs then share y.
for (route in c("wait", "poll", "map")) {
    gate <- new.env(parent = emptyenv())
    gate$ready <- gate$open <- gate$done <- FALSE
    count <- 0L
    read <- function(i, y, z) {
        if (i == 1L) {
            while (!gate$ready) {}
            return(y)
        }
        gate$ready <- TRUE
        while (!gate$open) {}
        c(z, y)
    }
    observe <- function() {
        while (!gate$done) {}
        42L
    }
    answer <- mtlapply(1:2, read, y = {
        count <- count + 1L
        gate$open <- TRUE
        switch(route,
               wait = wait(background(observe)),
               poll = { while (!gate$done) thread_poll(); 42L },
               map = mtlapply(1L, function(i) observe())[[1L]])
    }, z = {
        gate$done <- TRUE
        47L
    })
    stopifnot(count == 1L, identical(answer, list(42L, c(47L, 42L))))
}

# Leaving a nested force can return to an outer argument's handler.
# The second runner receives the interrupted force as a catchable error.
gate <- new.env(parent = emptyenv())
gate$ready <- gate$open <- FALSE
answer <- mtlapply(1:2, function(i, y, z) {
    if (i == 1L) {
        while (!gate$ready) {}
        return(y)
    }
    gate$ready <- TRUE
    while (!gate$open) {}
    tryCatch(z, error = conditionMessage)
}, y = withRestarts({
    gate$open <- TRUE
    repeat thread_poll()
}, leave = function() 42L), z = invokeRestart("leave"))
stopifnot(identical(answer, list(42L, "map argument evaluation was interrupted")))

# A child may be the first reader of a supplied argument. Its caller
# is waiting for it, and the argument in turn waits on a fresh future.
# The argument still uses the map caller's generator exactly once.
reader <- function(i, y) wait(background(list(y, y)))
forward <- function(i, ...) wait(background(list(..1, ..1)))
indirect <- function(i, y) {
    read <- function() y
    wait(then(background(i), function(k) list(read(), read())))
}
for (kind in c("Mersenne-Twister", "L'Ecuyer-CMRG")) {
    set.seed(35L, kind)
    invisible(runif(6L))
    shared <- runif(2L)
    invisible(runif(6L))
    after <- runif(3L)
    for (compile in list(identity, compiler::cmpfun))
        for (fun in list(reader, forward, indirect))
            for (width in c(1L, 2L)) {
                options(threads = width)
                count <- 0L
                set.seed(35L, kind)
                answer <- mtlapply(1:3, compile(fun), y = {
                    count <- count + 1L
                    draw <- runif(2L)
                    stopifnot(identical(wait(background(47L)), 47L))
                    draw
                })
                stopifnot(identical(answer, rep(list(list(shared, shared)), 3L)),
                          count == 1L, identical(runif(3L), after))
            }
}

# A child inside an inner map can request an outer map's argument,
# even when the inner map has its own supplied arguments.
options(threads = 1L)
for (nested in list(function(i, y) mtlapply(1L, function(j) wait(background(y))),
                    function(i, y) mtlapply(1L, function(j, z) wait(background(y)),
                                             z = stop("unused"))))
    stopifnot(identical(mtlapply(1L, nested, y = wait(background(47L))),
                        list(list(47L))))

# A force can ask another child to read a different argument of the
# same map. Keep duplicate readers of y parked while servicing z.
for (width in c(1L, 2L)) {
    options(threads = width)
    gate <- new.env(parent = emptyenv())
    answer <- mtlapply(1:2, function(i, y, z) {
        if (i == 1L) gate$read <- function() z
        else while (is.null(gate$read)) {}
        wait(background(y))
    }, y = wait(background(gate$read())), z = wait(background(47L)))
    stopifnot(identical(answer, list(47L, 47L)))
}

# A session running the serial loop can also poll its child. Keep the
# first force independent of wait(), which only collects a ready result.
options(threads = 1L)
for (check in c(FALSE, TRUE)) {
    gate <- new.env(parent = emptyenv())
    answer <- mtlapply(1L, function(i, y) {
        child <- background({ force(y); gate$ready <- TRUE; y })
        if (check) while (!resolved(child)) {}
        else while (is.null(gate$ready)) thread_poll()
        wait(child)
    }, y = wait(background(42L)))
    stopifnot(identical(answer, list(42L)))
}

# A child reading just this name makes one request for the binding and
# another for its value. Neither request needs exclusive access.
answer <- mtlapply(1L, function(i, y) {
    gate$child <- background(y)
    wait(gate$child)
}, y = 42L)
info <- thread_info(gate$child)
stopifnot(identical(answer, list(42L)), info[["exclusive"]] == 0,
          info[["requests"]] >= info[["session_requests"]])

# Leave the map while the first child is requesting y. The interruption
# must not restart y or prevent the other child from reading z.
for (request_cancel in c(TRUE, FALSE)) {
    left <- withRestarts(mtlapply(1L, function(i, y, z) {
        gate$first <- background(y)
        gate$other <- background(z)
        wait(gate$first)
    }, y = {
        stopifnot(identical(wait(background(42L)), 42L))
        if (request_cancel) stopifnot(cancel(gate$first))
        invokeRestart("leave")
    }, z = 47L), leave = function() TRUE)
    first <- tryCatch(wait(gate$first), error = identity)
    stopifnot(isTRUE(left), identical(wait(gate$other), 47L),
              inherits(first, "thread_error"))
    if (request_cancel) stopifnot(inherits(first, "thread_cancelled"))
    else stopifnot(identical(conditionMessage(first), "map argument evaluation was interrupted"))
}

options(threads = 3L)

# A factory can return a closure without touching an argument. The first
# call forces it in its original environment. Subsequent calls just read.
factory <- function(f) function(i) f(i)
for (compile in list(identity, compiler::cmpfun)) {
    calls <- 0L
    use <- compile(factory({
        calls <<- calls + 1L
        gc()
        function(i) i + 1L
    }))
    stopifnot(calls == 0L,
              identical(mtlapply(1:12, use), as.list(2:13)), calls == 1L)
    job <- background(use, 42L)
    stopifnot(identical(wait(job), 43L), thread_info(job)[["exclusive"]] == 0)
}

# A function lookup can encounter a non-function promise before the
# actual function. It must continue searching after the first force.
outer <- function() {
    delayedAssign("sum", 7L)
    function() sum(sum, 1L)
}
run <- outer()
stopifnot(identical(wait(background(run())), 8L))

# Reading a group must preserve evaluation order across a missing-value
# callback, a delayed binding, and a binding changed by that promise.
for (hash in c(TRUE, FALSE)) {
    e <- new.env(hash = hash)
    e$last <- 0L
    delayedAssign("first", { e$last <- 42L; 1L }, assign.env = e)
    log <- new.env()
    log$count <- 0L
    miss <- function(name) { log$count <- log$count + 1L; -1L }
    read <- function() mget(c("absent", "first", "last"), e, ifnotfound = list(miss))
    stopifnot(identical(wait(background(read())), list(absent = -1L, first = 1L, last = 42L)),
              log$count == 1L)
    delayedAssign("more", { gc(); 2L }, assign.env = e)
    stopifnot(identical(wait(background(as.list(e))), as.list(e)))
}

# Errors unwind the same promise stack as in a foreground call. A later
# retry observes the interrupted evaluation and can complete it.
attempts <- 0L
delayedAssign("later", {
    attempts <- attempts + 1L
    if (attempts == 1L) stop("first attempt")
    12L
})
err <- tryCatch(wait(background(later)), error = identity)
stopifnot(inherits(err, "thread_error"), identical(conditionMessage(err), "first attempt"),
          identical(suppressWarnings(later), 12L), attempts == 2L)

# A default can publish its own frame and then fail. The same job can
# catch the error and retry before returning control to the session.
retry_default <- function(x = {
    n <- n + 1L
    if (n == 1L) {
        wait(background(0L))
        stop("first")
    }
    47L
}) {
    n <- 0L
    first <- tryCatch(x, error = conditionMessage)
    list(first, suppressWarnings(x), n)
}
for (fun in list(retry_default, compiler::cmpfun(retry_default)))
    stopifnot(identical(wait(background(fun)), list("first", 47L, 2L)))

# Publishing two nested defaults records both marks. Finishing the
# original job during a new attempt must leave the new mark alone.
gate <- new.env(parent = emptyenv())
run <- function(x = y, y = {
    if (is.null(gate$failed)) {
        wait(background(0L))
        gate$failed <- TRUE
        stop("first")
    }
    if (is.null(gate$retry)) {
        gate$retry <- TRUE
        gate$release <- TRUE
        wait(gate$job)
        tryCatch(gate$read(), error = conditionMessage)
    } else -1L
}) {
    first <- tryCatch(x, error = conditionMessage)
    gate$read <- function() y
    while (is.null(gate$release)) {}
    first
}
gate$job <- background(run)
while (is.null(gate$read) && !resolved(gate$job)) thread_poll()
expected <- tryCatch((function(x = x) x)(), error = conditionMessage)
stopifnot(identical(suppressWarnings(gate$read()), expected),
          identical(wait(gate$job), "first"))
cat("Shared argument promises, grouped reads and unwind passed\n")
