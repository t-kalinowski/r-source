library(threadpolicy)
options(threads = 3L, warn = 2)
invisible(compiler::enableJIT(0))

parked <- function(f) {
    while (!resolved(f) && !thread_info(f)[["waiting"]]) thread_poll()
    stopifnot(thread_info(f)[["waiting"]] == 1, thread_status(f) == "running")
}

# Force two waits at separate points in the expression. The second
# producer cannot complete until the first value is on the reader's stack.
one <- two <- FALSE
e <- new.env(parent = emptyenv())
a <- background({ while (!one) {} ; list(e, 17L) })
b <- background({ while (!two) {} ; 25L })
cjob <- background({
    local <- list(1:1000, new.env())
    x <- wait(a)
    e$read <- TRUE
    list(x[[1L]], x[[2L]] + wait(b), local[[1L]])
})
parked(cjob)
invisible(gc())
one <- TRUE
stopifnot(identical(wait(a), list(e, 17L)))
# Publication can precede the reader's return from its first wait.
while (is.null(e$read) && !resolved(cjob)) thread_poll()
parked(cjob)
rm(a)
invisible(gc())
two <- TRUE
stopifnot(identical(wait(cjob), list(e, 42L, 1:1000)),
          thread_info(cjob)[["waiting"]] == 0)

# Every slot except the producer can park. Dropping both intermediate
# handles must preserve the suspended calls and the futures they read.
gate <- FALSE
chain <- function() {
    first <- background({ while (!gate) {} ; 40L })
    second <- background(wait(first) + 1L)
    parked(second)
    third <- background(wait(second) + 1L)
    parked(third)
    rm(first, second)
    third
}
last <- chain()
invisible(gc())
gate <- TRUE
stopifnot(identical(wait(last), 42L))

# wait_any uses completion order and keeps the first occurrence of a
# repeated handle. Selecting a failure must not signal it.
select_first <- function(x) wait_any(x)
failed <- background(stop("early failure"))
stopifnot(wait_any(list(failed)) == 1)
done <- background(12L)
stopifnot(identical(wait(done), 12L))
for (compiled in c(FALSE, TRUE)) {
    fn <- if (compiled) compiler::cmpfun(select_first) else select_first
    selected <- background(fn, list(done, failed, failed))
    stopifnot(is.null(wait(background(fn, list()))), identical(wait(selected), 2))
    # The base wait_any wrapper itself is compiled in both cases.
    if (compiled) stopifnot(thread_info(selected)[["bytecode"]] > baseline)
    else baseline <- thread_info(selected)[["bytecode"]]
    bad <- tryCatch(wait(background(fn, list(done, 1L))), error = identity)
    stopifnot(inherits(bad, "thread_error"),
              grepl("expected a live native thread future", conditionMessage(bad), fixed = TRUE))
}

# A suspended worker may hold the last reference to a future. Collect
# its local list and both producer frames together, then release only one.
one <- two <- FALSE
slow <- background({ while (!one) {} ; 21L })
fast <- background({ while (!two) {} ; 42L })
reader <- background(wait_any(list(slow, fast, fast)))
parked(reader)
rm(fast)
invisible(gc())
two <- TRUE
stopifnot(identical(wait(reader), 2), !resolved(slow),
          thread_info(reader)[["waiting"]] == 0)
one <- TRUE
stopifnot(identical(wait(slow), 21L))

# A native caller can replace the element of the original list while
# the reader is parked. The reader still needs the handle it selected.
gate <- FALSE
handles <- list(background({ while (!gate) {} ; 7L }))
released <- FALSE
invisible(reg.finalizer(handles[[1L]], function(x) released <<- TRUE))
reader <- background(select_first, handles)
parked(reader)
native_clear_first(handles)
invisible(gc())
stopifnot(is.null(handles[[1L]]), !released, !resolved(reader))
gate <- TRUE
stopifnot(identical(wait(reader), 1))
invisible(gc())
stopifnot(released)

# The session can also run a host callback while it is waiting. Keep
# the only handle alive across collection inside that callback.
gate <- released <- FALSE
handles <- list(background({ while (!gate) {} ; 7L }))
invisible(reg.finalizer(handles[[1L]], function(x) released <<- TRUE))
selected <- wait_any(native_on_poll(handles, function() {
    native_clear_first(handles)
    invisible(gc())
    stopifnot(!released)
    gate <<- TRUE
}))
stopifnot(is.null(handles[[1L]]), identical(selected, 1))
invisible(gc())
stopifnot(released)

# Cancelling a selection releases the slot. Cancelling a producer
# completes the selection, without raising that producer's condition.
gate <- FALSE
parent <- background({ while (!gate) {} ; 10L })
drop <- background(wait_any(list(parent)))
keep <- background(wait_any(list(parent)))
parked(drop)
parked(keep)
stopifnot(cancel(drop), inherits(tryCatch(wait(drop), error = identity), "thread_cancelled"),
          !resolved(parent), !resolved(keep), cancel(parent),
          identical(wait(keep), 1))

# Cancelling one waiter must not cancel its producer or a sibling.
gate <- FALSE
parent <- background({ while (!gate) {} ; stop("producer failed") })
drop <- background(wait(parent))
keep <- background(wait(parent))
parked(drop)
parked(keep)
stopifnot(cancel(drop), inherits(tryCatch(wait(drop), error = identity), "thread_cancelled"),
          !resolved(parent), !resolved(keep))
gate <- TRUE
err <- tryCatch(wait(keep), error = identity)
stopifnot(inherits(err, "thread_error"), grepl("producer failed", conditionMessage(err)))

# A genuine cycle can remain parked. Cancelling either waiter breaks
# it and makes the other runnable without inspecting a chain of waits.
gate <- FALSE
older <- background({ while (!gate) {} ; wait(newer) })
newer <- background(wait(older))
parked(newer)
gate <- TRUE
parked(older)
invisible(gc())
stopifnot(!resolved(newer), cancel(older),
          inherits(tryCatch(wait(older), error = identity), "thread_cancelled"),
          inherits(tryCatch(wait(newer), error = identity), "thread_cancelled"))

# A blocked continuation can win the selection by cancellation. The
# reader gives up its slot while both targets are still pending.
options(threads = 2L)
start <- gate <- FALSE
producer <- background({ while (!gate) {} ; 5L })
reader <- background({ while (!start) {} ; wait_any(list(producer, queued)) })
queued <- then(producer, identity)
start <- TRUE
parked(reader)
stopifnot(thread_status(queued) == "queued", cancel(queued),
          identical(wait(reader), 2), !resolved(producer))
gate <- TRUE
stopifnot(identical(wait(producer), 5L))

# A worker may read the count, but only the session delivers the data.
# Add two registrations for one future while the reader is parked.
events <- thread_events()
gate <- FALSE
producer <- background({ while (!gate) {} ; TRUE })
reader <- background({
    before <- events$pending()
    wait(producer)
    c(before, events$pending())
})
parked(reader)
payload <- new.env(parent = emptyenv())
payload$n <- 42L
events$add(producer, payload)
events$add(producer, NULL)
rm(payload)
invisible(gc())
gate <- TRUE
stopifnot(identical(wait(reader), c(0L, 1L)), native_readable(events$fd))
ready <- events$poll()
stopifnot(length(ready) == 2L, identical(ready[[1L]]$n, 42L),
          is.null(ready[[2L]]), !native_readable(events$fd))

options(threads = 1L)
gate <- FALSE
reader <- background({ while (!gate) {} ; wait_any(list(later)) })
later <- background(3L)
gate <- TRUE
stopifnot(identical(wait(reader), 1),
          identical(wait(later), 3L))

# A waits on B and C. B waits on A. C finishes and releases A, which
# can then release B. No participant has to choose a dependency path.
start <- FALSE
a <- background({ while (!start) {} ; wait_any(list(b, b, cjob)) })
b <- background(wait(a) + 39L)
cjob <- background(1L)
start <- TRUE
stopifnot(identical(wait(a), 3), identical(wait(b), 42))
a <- background(15L)
b <- background(27L)
stopifnot(identical(wait(background(wait(a) + wait(b))), 42L))
cat("Dynamic waits, suspended roots, cancellation and recovery from cycles passed\n")
