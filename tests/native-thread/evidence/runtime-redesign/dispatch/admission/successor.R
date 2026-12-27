options(threads = 2L, warn = 2)
held <- background(repeat {})
while (thread_status(held) == "queued") thread_poll()

# The first runner queues a future behind the map. Forcing y parks it
# so the only free worker has to start another runner. Polling leaves
# the future in place until the remaining inputs finish.
gate <- new.env(parent = emptyenv())
gate$started <- FALSE
visit <- function(i, y) {
    if (i == 1L) {
        gate$child <- background({ gate$started <- TRUE; 42L })
        stopifnot(thread_status(gate$child) == "queued")
        return(y)
    }
    gate$started
}
out <- mtlapply(1:4, visit, y = {
    while (!resolved(gate$child)) thread_poll()
    wait(gate$child)
})
stopifnot(identical(out, list(42L, FALSE, FALSE, FALSE)),
          gate$started, identical(wait(gate$child), 42L), cancel(held),
          inherits(tryCatch(wait(held), error = identity), "thread_cancelled"))
rm(gate, held)
invisible(gc())
thread_poll()
stopifnot(thread_info()$live_tasks == 0L)
cat("A queued future ran after the remaining map inputs\n")
