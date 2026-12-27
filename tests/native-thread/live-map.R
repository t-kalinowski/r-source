options(threads = 1L, warn = 2)

calls <- 0L
visit <- function(i) calls <<- calls + 1L
stopifnot(identical(mtlapply(1:3, visit), as.list(1:3)), calls == 3L,
          thread_info()$workers == 0L)

# The caller evaluates the original promise when an input requests it.
# A failure unwinds the map and wakes parked runners for cancellation.
options(threads = 2L)
problem <- errorCondition("bad dot", class = "dot_error")
bad <- tryCatch(mtlapply(1:20, function(i, y) y, y = stop(problem)),
                error = identity)
while (thread_info()$pending) thread_poll()
stopifnot(identical(bad, problem), thread_info()$workers == 2L)

# Each invocation sees the same mutable object through its own argument.
target <- new.env(parent = emptyenv())
mapped <- mtlapply(1:10, function(i, shared) shared, shared = target)
stopifnot(all(vapply(mapped, identical, FALSE, target)))

# While one worker holds the first input, the other must be able to
# claim *every* later input, including the one immediately after it.
gate <- new.env(parent = emptyenv())
gate$last <- FALSE
gate$second <- FALSE
visit <- function(i) {
    if (i == 1L) {
        while (!gate$last) {}
        return(gate$second)
    }
    if (i == 2L) gate$second <- TRUE
    if (i == 37L) gate$last <- TRUE
    i
}
stopifnot(identical(mtlapply(1:37, visit), c(list(TRUE), as.list(2:37))))

# Only the worker that joined this map has a live evaluation. Once the
# unrelated job finishes, its worker must be able to take the next input.
started <- release <- joined <- FALSE
active <- NULL
busy <- background(while (!release) {})
while (thread_status(busy) == "queued") {}
observe <- function() {
    if (!started) return(threadpolicy::native_on_poll(NULL, observe))
    active <<- thread_info()
    release <<- TRUE
}
join <- function(i) {
    if (i == 1L) {
        started <<- TRUE
        while (!joined) {}
    }
    if (i == 2L) joined <<- TRUE
    i
}
values <- mtlapply(threadpolicy::native_on_poll(1:3, observe), join)
stopifnot(identical(values, as.list(1:3)), is.null(wait(busy)),
          active$pending == 2L, active$live_tasks == 2L)

# A warning can leave the map with no running interpreter. Until the
# caller admits a new runner it still represents pending work.
held <- background(repeat {})
while (thread_status(held) == "queued") {}
options(warn = 0L)
pending <- NULL
values <- withCallingHandlers(mtlapply(1:2, function(i) {
    if (i == 1L) warning("continue")
    i
}), warning = function(w) {
    pending <<- thread_info()$pending
    invisible(gc())
    invokeRestart("muffleWarning")
})
stopifnot(identical(values, as.list(1:2)), pending == 2L, cancel(held),
          inherits(tryCatch(wait(held), error = identity), "thread_cancelled"))
rm(held)
options(warn = 2L)

# Force one worker to claim every input. A live map should need just
# its result list, with no second copy of the answers or their indices.
busy <- background(repeat {})
while (thread_status(busy) == "queued") {}
n <- 16384L
inspect <- compiler::cmpfun(function(i) {
    if (i == 1L) gc()["Vcells", "used"] else NULL
})
before <- gc()["Vcells", "used"]
live <- mtlapply(seq_len(n), inspect)
# At width two even a single auxiliary vector reserved for this runner
# would require another n / 2 cells.
stopifnot(live[[1L]] - before < n + n / 2,
          all(vapply(live[-1L], is.null, FALSE)))
rm(live)

# On this worker the first input needs the last one to run even
# after its own argument is ready. With two parked inputs,
# two runners can finish their callbacks before anyone claims the last
# input. Only one of them needs to keep going.
for (parked in 1:2) {
    gate <- new.env(parent = emptyenv())
    gate$started <- gate$first <- gate$done <- FALSE
    gate$second <- parked == 1L
    calls <- 0L
    visit <- function(i, token) {
        if (i <= parked) force(token)
        if (i == 1L) {
            gate$first <- TRUE
            while (!gate$done) {}
        } else if (i == parked + 2L) {
            gate$done <- TRUE
        } else {
            if (i == parked + 1L) gate$started <- TRUE
            else gate$second <- TRUE
            while (!gate$first || !gate$second) {}
        }
        i
    }
    input <- seq_len(parked + 2L)
    answer <- mtlapply(input, visit, token = {
        calls <- calls + 1L
        while (!gate$started) thread_poll()
        TRUE
    })
    stopifnot(calls == 1L, identical(answer, as.list(input)))
}

# Every preceding answer must survive local and shared collections,
# including promotion of the runner while the list is still hidden.
make <- function(i) {
    switch(1L + i %% 4L, NULL, rep.int(i, 4096L), list(i, i + 1L),
           function() i)
}
produce <- function(i) {
    if (i == 1L) gctorture2(3L)
    if (i %% 8L == 0L) invisible(gc(full = i %% 16L == 0L))
    if (i == 39L) invisible(parse(text = "42L"))
    make(i)
}
items <- setNames(1:81, paste0("slot", 1:81))
kept <- mtlapply(items, produce)
invisible(gc(full = FALSE))
stopifnot(identical(names(kept), names(items)))
for (i in items) {
    if (i %% 4L == 3L)
        stopifnot(identical(kept[[i]](), i))
    else stopifnot(identical(kept[[i]], make(i)))
}
rm(kept)

# Discarding a completed map releases the entire list.
discard <- function() {
    invisible(mtlapply(seq_len(n), function(i) NULL))
    invisible(NULL)
}
discard()
before <- gc()[2L, "used"]
discard()
after <- gc()[2L, "used"]
stopifnot(cancel(busy), after - before < n / 8L,
          inherits(tryCatch(wait(busy), error = identity), "thread_cancelled"))
rm(busy)
invisible(gc())

options(threads = 3L)
e <- new.env(parent = emptyenv())
e$n <- 42L
values <- rep(list(e), 37L)
stopifnot(identical(mtlapply(values, identity), values))

# Each runner owns its loop index. A returned closure may retain it.
closures <- mtlapply(1:37, function(i) function() i)
invisible(gc())
stopifnot(identical(vapply(closures, function(f) f(), 0L), 1:37))

# Retain one alias from each result after the list itself is gone. Early
# publication of one environment must leave the other environments and
# temporary cells independent, even across mixed-page reuse.
options(threads = 2L)
published <- new.env(parent = emptyenv())
build_value <- function(i) {
    tmp <- vector("list", 127L)
    e <- new.env(parent = emptyenv())
    e$self <- e
    e$x <- list(i, rep.int(i, 16L))
    if (i == 1L) published$first <- e
    tmp <- NULL
    if (i %% 5L == 0L) invisible(gc(full = FALSE))
    list(e, e, function() e$self$x)
}
results <- mtlapply(1:80, build_value)
stopifnot(identical(results[[1L]][[1L]], published$first),
          all(vapply(results, function(x) identical(x[[1L]], x[[2L]]), FALSE)))
kept <- lapply(results, `[[`, 3L)
rm(results)
invisible(gc())
for (pass in 1:3) {
    invisible(mtlapply(1:80, function(i) list(i, rep.int(i + 1L, 16L))))
    invisible(gc())
    for (i in 1:80)
        stopifnot(identical(kept[[i]](), list(i, rep.int(i, 16L))))
}
published$first$x <- "changed"
stopifnot(identical(kept[[1L]](), "changed"))
options(threads = 3L)

# A worker can run its own apply loop. Have a [[ method keep the
# first subscript in a private environment while later calls collect.
`[[.indexed` <- function(x, i, ...) {
    held <- attr(x, "held")
    if (i == 1L) held$value <- i
    unclass(x)[[i]]
}
indices <- function() {
    held <- new.env()
    x <- structure(as.list(1:4), class = "indexed", held = held)
    a <- vapply(x, identity, 0L)
    first <- held$value
    held$value <- NULL
    b <- mapply(function(x, y, z) x + y + z, y = x, x = 1:2,
                MoreArgs = list(z = 5L), SIMPLIFY = FALSE)
    list(first, held$value, a, b)
}
expected <- list(1L, 1L, 1:4, list(7L, 9L, 9L, 11L))
collect <- function(fn) {
    gctorture2(1L)
    fn()
}
for (fn in list(indices, compiler::cmpfun(indices)))
    stopifnot(identical(fn(), expected),
              identical(wait(background(collect, fn)), expected))

# vapply copies each result into its own column. A callback can return
# a shared compact range or construct one in the worker.
columns <- function(x) vapply(list(x, x), identity, x)
ranges <- function() vapply(1:3, function(i) i:(i + 3L), integer(4L))
n <- 4096L
for (fn in list(columns, compiler::cmpfun(columns))) {
    for (x in list(n:1L, as.double(seq_len(n)))) {
        stopifnot(!threadpolicy::native_materialized(x))
        job <- background(fn, x)
        result <- wait(job)
        stopifnot(!threadpolicy::native_materialized(x), identical(result, fn(x)))
    }
}
for (fn in list(ranges, compiler::cmpfun(ranges)))
    stopifnot(identical(wait(background(collect, fn)), fn()))

# This session ALTREP class supplies elements without a data pointer.
for (n in c(1L, 4L)) {
    bytes <- threadpolicy::native_lazy_raw(n, function(i) as.raw(i))
    stopifnot(identical(columns(bytes), columns(as.raw(seq_len(n)))))
}

# The apply loops use fixed names for their index and argument list.
# A worker needs binding lookups, but no requests to intern these names.
loops <- function(n) {
    for (i in seq_len(n)) {
        a <- lapply(1:2, identity)
        b <- vapply(1:2, identity, 0L)
        c <- mapply(identity, 1:2, SIMPLIFY = FALSE)
    }
    list(a, b, c)
}
for (fn in list(loops, compiler::cmpfun(loops))) {
    job <- background(fn, 24L)
    stopifnot(identical(wait(job), fn(24L)))
    cost <- thread_info(job)
    stopifnot(cost[["requests"]] == cost[["lookups"]])
}
rm(job)
invisible(gc())

# Recursive mapping preserves the list structure in replace mode and
# leaves the original elements alone when a callback edits its input.
tree <- list(a = list(ids = 1:3, text = "keep"),
             b = list(n = c(1.5, 2.5), empty = list()), flag = TRUE)
recursive <- function(x) {
    bump <- function(x, by) {
        x[1L] <- x[1L] + by
        x
    }
    numeric <- c("integer", "numeric")
    list(rapply(x, bump, numeric, how = "replace", by = 7L),
         rapply(x, bump, numeric, deflt = NA, how = "list", by = 7L),
         rapply(x, length, how = "unlist"))
}
for (fn in list(recursive, compiler::cmpfun(recursive))) {
    expected <- fn(tree)
    stopifnot(identical(wait(background(fn, tree)), expected),
              identical(mtlapply(rep(list(tree), 9L), fn), rep(list(expected), 9L)),
              identical(tree$a$ids, 1:3), identical(tree$b$n, c(1.5, 2.5)))
}

retain <- function(x) {
    gctorture2(1L)
    rapply(x, function(value) function() value, how = "list")
}
held <- wait(background(retain, list(first = list(ref = e), last = 42L)))
invisible(gc())
stopifnot(identical(held$first$ref(), e), identical(held$last(), 42L))

# The outer list computes each branch on demand. Keep the whole branch
# alive while the callback on the first leaf collects and submits work.
branches <- threadpolicy::native_lazy_list(1L, function(i) {
    visits <<- visits + 1L
    ref <- new.env(parent = emptyenv())
    ref$id <- i
    reg.finalizer(ref, function(e) released <<- TRUE)
    list(first = i, last = ref)
})
submit <- function(value) {
    if (is.integer(value)) {
        invisible(gc())
        stopifnot(!released)
    }
    background(identity, value)
}
for (how in c("list", "replace")) for (depth in 1:2) {
    visits <- 0L
    released <- FALSE
    x <- if (depth == 1L) branches else list(branches)
    jobs <- rapply(x, submit, how = how)[[rep(1L, depth)]]
    stopifnot(visits == 1L, identical(wait(jobs$first), 1L),
              identical(wait(jobs$last)$id, 1L))
    rm(jobs)
    invisible(gc())
    thread_poll()
    stopifnot(released)
}

# The fixed input name is common to every leaf.
tree_cost <- function(n) {
    x <- as.list(seq_len(n))
    job <- background(rapply(x, identity, how = "list"))
    stopifnot(identical(wait(job), x))
    info <- thread_info(job)
    info[["requests"]] - info[["lookups"]]
}
stopifnot(tree_cost(2L) == 0, tree_cost(64L) == 0)

x <- setNames(1:137, rep(c("one", "", "one", NA), length.out = 137))
f <- function(i, unused) if (i %% 3L) i + e$n else NULL
for (input in list(x, as.list(x), list(), integer()))
    stopifnot(identical(mtlapply(input, f, unused = stop("unused")),
                        lapply(input, f, unused = stop("unused"))))

# Dots belong to this call. Force each once in the caller, including GC.
calls <- 0L
forward <- function(...) mtlapply(x, function(i, a, b, unused)
    if (i == 1L) NULL else list(i + a, b), ...)
out <- forward(a = { calls <<- calls + 1L; gc(); 7L }, b = e,
               unused = stop("unused"))
stopifnot(calls == 1L, identical(out, lapply(x, function(i)
    if (i == 1L) NULL else list(i + 7L, e))))

# Once forced, a shared argument is an ordinary read. The session
# should not have to serve a request for every input.
increment <- function(i, delta) i + delta
before <- thread_info()$session_requests
out <- mtlapply(1:1200, increment, delta = { calls <- calls + 1L; 2.5 })
sent <- thread_info()$session_requests - before
stopifnot(calls == 2L, identical(out, as.list(1:1200 + 2.5)), sent < length(out))

# Register a host event from the first runner's warning handler, once
# the map is active. Collect before letting the other workers finish.
library(threadpolicy)
options(warn = 0L)
gate <- FALSE
deliver <- function(i, first) {
    if (i == 1L) {
        warning("ready")
        return(first)
    }
    while (!gate) {}
    i
}
out <- withCallingHandlers(mtlapply(1:12, deliver, first = e), warning = function(w) {
    stopifnot(conditionMessage(w) == "ready")
    native_on_poll(NULL, function() {
        stopifnot(thread_info()$pending > 0L)
        invisible(gc())
        gate <<- TRUE
    })
    invokeRestart("muffleWarning")
})
stopifnot(gate, identical(out, c(list(e), as.list(2:12))), thread_info()$live_tasks == 0L)

# A warning handler starts work before another input can request y.
# Parked inputs must release their slots for the handler's work.
nested <- function(run) {
    open <- FALSE
    calls <- 0L
    runner <- function(i, y) {
        if (i == 1L) {
            warning("first")
            return(i)
        }
        while (!open) {}
        y
    }
    out <- withCallingHandlers(
        mtlapply(1:12, runner, y = {calls <- calls + 1L; gc(); e}),
        warning = function(w) {
            stopifnot(conditionMessage(w) == "first", calls == 0L)
            open <<- TRUE
            stopifnot(identical(run(), as.list(1:3)))
            invokeRestart("muffleWarning")
        })
    stopifnot(calls == 1L, identical(out, c(list(1L), rep(list(e), 11L))))
}
nested(function() mtlapply(1:3, identity))
nested(function() wait(background(as.list, 1:3)))
nested(function() {
    f <- background(as.list, 1:3)
    stopifnot(wait_any(list(f)) == 1L)
    wait(f)
})
options(warn = 2L)

calls <- 0L
late <- mtlapply(1:13, function(i, y) function() y, y = {
    calls <<- calls + 1L
    e
})
invisible(gc())
stopifnot(calls == 0L, identical(late[[1]](), e), identical(late[[13]](), e),
          calls == 1L)

# Captured dots refer to the original promise across every map position.
make <- function(...) function(i, y) ..1 + y
chose <- 0L
read <- make({ chose <<- chose + 1L; 1L })
stopifnot(identical(mtlapply(1:20, read, y = 1L), rep(list(2L), 20L)), chose == 1L)

stopifnot(identical(mtlapply(1:20, `+`, 1L), as.list(2:21)))

# The workers all write the same value. The order of the writes is immaterial.
updated <- mtlapply(values, function(x) x$n <- 0L)
stopifnot(identical(updated, rep(list(0L), length(values))), identical(e$n, 0L))

# An argument can wait on an earlier job while the map is running.
producer <- background(42L)
stopifnot(identical(mtlapply(1:3, function(i, y) y, y = wait(producer)),
                    rep(list(42L), 3L)))
rm(producer)
invisible(gc())

# While one worker is occupied, the other starts two inputs needing
# the same argument. A new job requested by that argument should run
# before the third input. Open the second input's gate only after the
# caller starts waiting for the new job.
old <- options(threads = 2L)
gate <- new.env(parent = emptyenv())
gate$ready <- gate$active <- gate$child <- FALSE
held <- background(repeat {})
while (thread_status(held) == "queued") thread_poll()
claim <- function(i, y) {
    if (i == 2L) {
        gate$active <- TRUE
        while (!gate$ready) {}
    }
    if (i == 3L) return(gate$child)
    y
}
out <- mtlapply(1:3, claim, y = {
    while (!gate$active) thread_poll()
    child <- background({ gate$child <- TRUE; 42L })
    wait(native_on_poll(child, function() gate$ready <- TRUE))
})
stopifnot(cancel(held), identical(out, list(42L, 42L, TRUE)),
          inherits(tryCatch(wait(held), error = identity), "thread_cancelled"))
options(old)

# A failed runner cancels its siblings even when another map slot spins.
other <- background(repeat {})
while (thread_status(other) == "queued") {}
failed <- tryCatch(mtlapply(1:3, function(i) {
    if (i == 2L) stop("map stopped")
    repeat {}
}), thread_error = identity)
invisible(gc())
while (thread_info()$pending > 1L) thread_poll()
stopifnot(identical(conditionMessage(failed), "map stopped"),
          thread_status(other) == "running", cancel(other),
          inherits(tryCatch(wait(other), error = identity), "thread_cancelled"))
cat("Direct map identity, indexing, order, lazy arguments and cancellation passed\n")
