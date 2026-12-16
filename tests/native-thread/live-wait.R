options(threads = 3L, threads.direct = TRUE, warn = 2)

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
    list(x[[1L]], x[[2L]] + wait(b), local[[1L]])
})
parked(cjob)
invisible(gc())
one <- TRUE
stopifnot(identical(wait(a), list(e, 17L)))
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

# An older producer must never park on a newer reader. The failing
# edge breaks the cycle and both workers can leave the evaluator.
gate <- FALSE
older <- background({ while (!gate) {} ; wait(newer) })
newer <- background(wait(older))
parked(newer)
gate <- TRUE
for (f in list(older, newer)) {
    err <- tryCatch(wait(f), error = identity)
    stopifnot(inherits(err, "thread_error"), grepl("unresolved", conditionMessage(err)))
}

options(threads = 1L)
a <- background(15L)
b <- background(27L)
stopifnot(identical(wait(background(wait(a) + wait(b))), 42L),
          thread_info()$snapshot_workers == 0L)
cat("Dynamic direct waits, suspended roots, cancellation and cycle rejection passed\n")
