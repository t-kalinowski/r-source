options(threads = 1L, warn = 2)

# Dependencies can be aliases, elements of a collection or captured by a
# closure. No worker may block waiting for a job in its own queue.
first <- background(19L)
second <- background(23L)
inputs <- list(left = first, right = second, again = first)
total <- function() wait(inputs$left) + wait(second)
job <- background(list(total(), lapply(inputs, wait), resolved(first),
                       thread_status(second)))
stopifnot(identical(wait(job), list(42L, list(left = 19L, right = 23L, again = 19L),
                                    TRUE, "succeeded")))
deferred <- then(first, function(x) function(y) x + y)
stopifnot(identical(wait(deferred)(23L), 42L))

# A snapshot starts after all its inputs succeed. Selection still uses
# their original completion order, even after reconstructing the values.
choose <- function(fs) {
    i <- wait_any(fs)
    values <- lapply(fs, wait)
    gc()
    list(i, values, wait_any(fs), wait_any(list()), resolved(fs[[i]]))
}
fs <- list(second, first, first)
choice <- list(2, list(23L, 19L, 19L), 2, NULL, TRUE)
for (fn in list(choose, compiler::cmpfun(choose)))
    stopifnot(identical(wait(background(fn(fs))), choice))
bad <- tryCatch(wait(background(wait_any(list(first, 1L)))), error = identity)
stopifnot(inherits(bad, "thread_error"),
          grepl("expected a captured native thread future", conditionMessage(bad), fixed = TRUE))

# Scheduling needs the parent's status, not a reconstruction of its value.
# Use one interpreter so the change in live vector cells is comparable.
n <- 131072L
large <- background(lapply(seq_len(n), function(i) list(i)))
invisible(wait_any(list(large)))
before <- wait(background(gc()[2L, "used"]))
check <- background({
    stopifnot(resolved(large), thread_status(large) == "succeeded",
              wait_any(list(large, first)) == 2)
    used <- gc()[2L, "used"]
    last <- wait(large)[[n]][[1L]]
    list(used, last)
})
answer <- wait(check)
stopifnot(identical(answer[[2L]], n), answer[[1L]] - before < n / 8)
rm(large, check)

# A snapshot map can select across direct and snapshot parents.
options(threads = 2L)
direct <- background(identity, 7L)
pairs <- list(list(direct, first), list(second, direct))
stopifnot(identical(mtlapply(pairs, wait_any), list(2, 1)))

# A published direct result still needs conversion for a snapshot.
# Drop the handle before the session has served the conversion.
consume <- function() {
    source <- background(identity, list(42L, rep(2, 10000L)))
    invisible(wait(source))
    background({ gc(); wait(source) })
}
copy <- consume()
invisible(gc())
thread_poll()
stopifnot(identical(wait(copy), list(42L, rep(2, 10000L))))

# A dependency waiting on two parents cannot take a runnable slot. Hold
# one indefinitely, let the other finish, then run an independent job.
gate <- background(repeat {})
while (thread_status(gate) == "queued") {}
value <- background(11L)
child <- background(wait(value) + wait(gate))
selector <- background(wait_any(list(value, gate)))
stopifnot(identical(wait(value), 11L), thread_status(child) == "queued",
          thread_status(selector) == "queued",
          identical(wait(background(42L)), 42L), cancel(child),
          inherits(tryCatch(wait(child), error = identity), "thread_cancelled"),
          !resolved(gate))

# Failure of one parent must release the child even if another never
# completes. The same rule applies to cancellation and downstream jobs.
bad <- background(stop("missing input"))
failure <- background(wait(gate) + wait(bad))
last <- then(failure, identity)
err <- tryCatch(wait(last), error = identity)
stopifnot(inherits(err, "thread_dependency_error"),
          grepl("missing input", conditionMessage(err), fixed = TRUE),
          !resolved(gate))
cancelled <- background(wait(gate) + wait(first))
stopifnot(cancel(gate),
          inherits(tryCatch(wait(selector), error = identity), "thread_dependency_error"),
          inherits(tryCatch(wait(cancelled), error = identity), "thread_dependency_error"))

# Keep only the join handle while its parents are queued. Share each
# predecessor's payload through collection and forwarding, even after GC.
options(threads = 1L)
gate <- background(repeat {})
while (thread_status(gate) == "queued") {}
join <- local({
    x <- background(rep(2, 100000L))
    y <- background(rep(3, 100000L))
    background({
        gc()
        stopifnot(wait_any(list(y, x)) == 2)
        list(wait(x), wait(y), wait(x))
    })
})
invisible(gc())
stopifnot(thread_status(join) == "queued", cancel(gate))
out <- wait(join)
stopifnot(identical(out, list(rep(2, 100000L), rep(3, 100000L), rep(2, 100000L))),
          thread_info(join)[["worker_copy_bytes"]] == 0,
          thread_info(join)[["result_shared_bytes"]] == 1600000)
out[[1]][1] <- 4
stopifnot(out[[3]][1] == 2, wait(join)[[1]][1] == 2)

# Repeated waits see one private reconstruction. A sibling and the
# original future cannot observe writes to a returned private environment.
state <- background({ e <- new.env(parent = emptyenv()); e$n <- 1L; e })
mutate <- background({
    e <- wait(state)
    e$n <- 2L
    wait(state)$n
})
stopifnot(identical(wait(mutate), 2L), identical(wait(state)$n, 1L),
          identical(wait(background(wait(state)$n)), 1L))

# Dropping an entire queued dependency graph must release every edge.
rm(list = ls())
invisible(gc())
thread_poll()
stopifnot(thread_info()$live_tasks == 0L)
busy <- background(repeat {})
while (thread_status(busy) == "queued") {}
local({
    parents <- lapply(1:100, function(i) background(i))
    leaves <- lapply(1:100, function(i) background(vapply(parents, wait, 0L)))
    invisible(NULL)
})
invisible(gc())
thread_poll()
stopifnot(thread_info()$live_tasks == 1L, thread_info()$pending == 1L, cancel(busy))
cat("Multiple futures, cancellation, dependency errors and graph lifetime passed\n")
