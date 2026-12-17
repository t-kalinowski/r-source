library(threadpolicy)
options(threads = 2L, warn = 2)

events <- thread_events()
fds <- c(thread_event_fd(), events$fd)
first <- background(0L)
stopifnot(identical(wait(first), 0L))

# A late subscription can wake the host even when the pool is idle.
start <- function() {
    events$add(first, "start")
    thread_poll()
    stopifnot(!native_readable(fds[1L]), native_readable(fds[2L]))
}

# Reuse the set after each drain. Only the subscriptions keep the
# continuations alive. Each new batch must read the new offset.
batch <- 0L
items <- 1:9
offset <- 0L
seen <- integer()
compute <- function(i) i + offset
drain <- function() {
    thread_poll()
    ready <- events$poll()
    if (!batch) {
        stopifnot(identical(ready, list("start")))
    } else {
        stopifnot(length(ready) %% 2L == 0L)
        for (j in 2L * seq_len(length(ready) %/% 2L)) {
            child <- ready[[j - 1L]]
            i <- ready[[j]]
            stopifnot(resolved(child), identical(wait(child), i + offset))
            seen <<- c(seen, i)
        }
        if (events$pending()) return(FALSE)
        stopifnot(identical(sort(seen), items))
    }
    stopifnot(!native_readable(fds[2L]), identical(events$poll(), list()),
              identical(events$fd, fds[2L]))
    if (batch == 3L) return(TRUE)
    batch <<- batch + 1L
    offset <<- batch * 100L
    seen <<- integer()
    for (i in items) {
        child <- then(background(compute, i), identity)
        events$add(child)
        events$add(child, i)
    }
    invisible(gc())
    stopifnot(events$pending() == length(items))
    FALSE
}
invisible(native_idle(fds, start, drain))
rm(first)
invisible(gc())
thread_poll()
stopifnot(batch == 3L, thread_info()$live_tasks == 0L,
          thread_info()$snapshot_workers == 0L)
cat("A blocking host reused one event set for three batches of continuations\n")
