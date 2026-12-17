library(threadpolicy)
options(threads = 1L, warn = 2)

# Hold the only worker so no job can finish until all subscriptions exist.
gate <- background(repeat {})
while (thread_status(gate) == "queued") {}
events <- thread_events()
second <- thread_events()
stopifnot(!native_readable(events$fd), !native_readable(second$fd))
descriptors <- function() sort(list.files("/proc/self/fd"))
before <- descriptors()
n <- 512L
jobs <- lapply(seq_len(n), function(i) background(i))
for (i in seq_along(jobs)) {
    events$add(jobs[[i]], i)
    second$add(jobs[[i]], -i)
}
stopifnot(identical(descriptors(), before), events$pending() == n,
          second$pending() == n, !native_readable(events$fd))

# Poll any subset of the completions without consuming another loop's
# signal. Subscribe again both before and after draining an event.
indices <- seq.int(1L, n, by = 2L)
stopifnot(all(vapply(jobs[indices], cancel, FALSE)))
for (i in indices) events$add(jobs[[i]], i)
stopifnot(native_readable(events$fd), native_readable(second$fd),
          identical(sort(unlist(events$poll())), rep(indices, each = 2L)),
          !native_readable(events$fd), native_readable(second$fd))
for (i in indices) events$add(jobs[[i]], i)
stopifnot(identical(sort(unlist(events$poll())), indices),
          identical(descriptors(), before))
rm(second)
invisible(gc())
stopifnot(cancel(gate))
even <- seq.int(2L, n, by = 2L)
stopifnot(identical(vapply(jobs[even], wait, 0L), even),
          native_readable(events$fd), identical(sort(unlist(events$poll())), even),
          !native_readable(events$fd), events$pending() == 0L)

# Dropping the last reference to a set and all of its live jobs in the
# same collection must work in either order of finalization.
rm(jobs, gate, events)
invisible(gc())
thread_poll()
abandon <- function() {
    set <- thread_events()
    gate <- background(repeat {})
    while (thread_status(gate) == "queued") {}
    set$add(gate)
    for (i in 1:20) set$add(background(i))
    # Direct expressions retain this frame for lookup. Drop both
    # bindings so the frame no longer keeps its own jobs reachable.
    rm(gate, set)
}
for (i in 1:8) {
    abandon()
    invisible(gc())
    stopifnot(wait(background(1L)) == 1L)
}
invisible(gc())
thread_poll()
stopifnot(thread_info()$live_tasks == 0L)
cat("Two event sets share 512 live futures without per-future descriptors\n")
