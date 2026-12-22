library(threadpolicy)
options(threads = 1L, warn = 2)

# Reading a child in another interpreter makes it shared in both. A
# sibling that nobody read should still be eligible for in-place updates.
box <- list(rep(7, 32L), raw(32L), list(42L), rep("abc", 32L))
stopifnot(!any(native_shared_elements(box)))
read_one <- function(x) {
    held <- x[[1L]]
    length(held)
}
stopifnot(wait(background(read_one, box)) == 32L,
          identical(native_shared_elements(box), c(TRUE, FALSE, FALSE, FALSE)))

# A chained subscript can take the child straight from the list to
# the bytecode stack without ever binding it to a local name.
first_number <- function(x) x[[1L]][[1L]]
for (fn in list(first_number, compiler::cmpfun(first_number))) {
    values <- list(rep(4, 32L), rep(5, 32L))
    stopifnot(!any(native_shared_elements(values)),
              identical(wait(background(fn, values)), 4),
              identical(native_shared_elements(values), c(TRUE, FALSE)))
}

# A stock-built extension can encounter the other children directly.
options(threads = 3L, threads.native = "concurrent")
probe <- function(i, x) native_shared_elements(x)
stopifnot(identical(mtlapply(1:12, probe, box), rep(list(rep(TRUE, 4L)), 12L)))
invisible(gc())
stopifnot(all(native_shared_elements(box)))

# Let the owner acquire and drop ordinary references while several
# workers borrow the same children. Check from the owner after the
# workers have gone away. A late decrement must not undo sharing.
options(threads = 5L)
make_values <- function(n) {
    x <- vector("list", n)
    for (i in seq_along(x)) x[[i]] <- rep.int(i, 4L)
    x
}
reference <- function(x) {
    for (i in seq_along(x)) {
        tmp <- x[[i]]
        tmp <- NULL
    }
}
probe_many <- function(i, x, ready) {
    ready[[as.character(i)]] <- TRUE
    while (!go) {}
    all(native_shared_elements(x))
}
control <- make_values(8192L)
reference(control)
stopifnot(!any(native_shared_elements(control)))
values <- make_values(8192L)
ready <- new.env(parent = emptyenv())
go <- FALSE
jobs <- lapply(1:5, function(i) background(probe_many, i, values, ready))
while (length(ready) != 5L) {
    stopifnot(!any(vapply(jobs, resolved, logical(1))))
    thread_poll()
}
go <- TRUE
reference(values)
stopifnot(all(vapply(jobs, wait, logical(1))))
invisible(gc())
stopifnot(all(native_shared_elements(values)))
rm(control, values, ready, jobs)
options(threads = 1L, threads.native = "auto")

# The registry holds only weak references to these environments.
finalized <- character()
record <- function(x) finalized <<- c(finalized, x$id)
watched <- function(id) {
    e <- new.env(parent = emptyenv())
    e$id <- id
    reg.finalizer(e, record)
    e
}

# Measure the number of requests through the first read of gate, then
# wait for a refresh in the loop. Both other reads are now in the past.
observe <- function() {
    saved <- list(keep)
    tmp <- discard
    tmp <- NULL
    while (!gate) {}
    function() saved
}
gate <- TRUE
keep <- discard <- NULL
control <- background(observe)
stopifnot(identical(wait(control)(), list(NULL)))
gate <- FALSE
keep <- watched("keep")
discard <- watched("discard")
job <- background(observe)
while (!resolved(job) && thread_info(job)[["lookups"]] <= thread_info(control)[["lookups"]])
    thread_poll()
stopifnot(!resolved(job))
rm(keep, discard)
invisible(gc())
stopifnot(identical(finalized, "discard"), !resolved(job))
gate <- TRUE
answer <- wait(job)
rm(job)
# The returned closure now keeps its own references after the handle dies.
invisible(gc())
thread_poll()
stopifnot(identical(finalized, "discard"), identical(answer()[[1L]]$id, "keep"))
rm(answer)
invisible(gc())
stopifnot(setequal(finalized, c("keep", "discard")))

# A native call on the session thread can sever the only shared edge
# to an object while a private frame still points to it.
first <- function(x) {
    saved <- x[[1L]]
    while (!gate) {}
    saved
}
control <- background(first, list(NULL))
stopifnot(is.null(wait(control)))
gate <- FALSE
parent <- list(watched("child"))
job <- background(first, parent)
while (!resolved(job) && thread_info(job)[["lookups"]] <= thread_info(control)[["lookups"]])
    thread_poll()
stopifnot(!resolved(job))
native_clear_first(parent)
invisible(gc())
stopifnot(is.null(parent[[1L]]), !"child" %in% finalized)
gate <- TRUE
stopifnot(identical(wait(job)$id, "child"))
rm(job)
invisible(gc())
thread_poll()
invisible(gc())
stopifnot("child" %in% finalized)

# An ordinary replacement after a native detach must still copy. The
# worker has already read this child. Exercise both interpreters with
# and without a GC.
read_child <- function(x) {
    held <- x[[1L]]
    while (!gate) {}
    held[[1L]]
}
for (fn in list(read_child, compiler::cmpfun(read_child))) {
    control <- background(fn, list(7))
    stopifnot(identical(wait(control), 7))
    for (mode in c("ordinary", "collect", "callback")) {
        gate <- FALSE
        alias <- rep(7, 1024L)
        parent <- list(alias)
        job <- background(fn, parent)
        while (!resolved(job) && thread_info(job)[["lookups"]] <= thread_info(control)[["lookups"]])
            thread_poll()
        stopifnot(!resolved(job))
        if (mode == "callback") {
            native_callback(function() evalq({
                native_clear_first(parent)
                alias[[1L]] <- 8
            }, globalenv()))
        } else {
            native_clear_first(parent)
            if (mode == "collect") invisible(gc())
            alias[[1L]] <- 8
        }
        gate <- TRUE
        stopifnot(identical(wait(job), 7), alias[[1L]] == 8, is.null(parent[[1L]]))
    }
}

# A queued call is the only owner of this argument. Its continuation
# keeps the task alive even after the parent handle is collected.
anchor <- background(identity, TRUE)
stopifnot(isTRUE(wait(anchor)))
blocker <- background(repeat { resolved(anchor) })
child <- local({
    parent <- background(identity, watched("queued"))
    then(parent, identity)
})
invisible(gc(full = FALSE))
invisible(gc())
thread_poll()
stopifnot(!"queued" %in% finalized, thread_status(child) == "queued",
          cancel(blocker), identical(wait(child)$id, "queued"))
rm(child)
invisible(gc())
thread_poll()
invisible(gc())
stopifnot("queued" %in% finalized)

# Losing the last future cancels the job. The ordinary evaluator must
# release its arguments even if no one ever waits or pumps the event fd.
spin <- function(value) repeat {}
abandoned <- background(spin, watched("orphan"))
while (thread_status(abandoned) == "queued") {}
rm(abandoned)
invisible(gc())
while (thread_info()$pending) {}
for (i in seq_len(10000L)) invisible(NULL)
invisible(gc())
stopifnot("orphan" %in% finalized)
cat("Session collection follows live worker references through publication\n")
