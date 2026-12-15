library(threadpolicy)
options(threads = 1L, warn = 2)
slow <- background(repeat {}, shared = FALSE)
while (thread_status(slow) == "queued") {}
fd <- thread_event_fd(slow)
stopifnot(identical(fd, thread_event_fd(slow)), !native_readable(fd))

# Queue behind an infinite task so registration necessarily precedes completion.
queued <- background(42L, shared = FALSE)
next_fd <- thread_event_fd(queued)
stopifnot(!native_readable(next_fd), cancel(queued), native_readable(next_fd),
          !native_readable(fd), cancel(slow))
stopifnot(inherits(try(wait(slow), silent = TRUE), "try-error"))
thread_poll()
stopifnot(native_readable(fd), native_readable(next_fd))

# Completion before registration is observable, even after draining the pool.
done <- background(7L, shared = FALSE)
stopifnot(identical(wait(done), 7L))
thread_poll()
stopifnot(native_readable(thread_event_fd(done)))

failed <- background(stop("test failure"), shared = FALSE)
failed_fd <- native_callback(function() thread_event_fd(failed))
stopifnot(inherits(try(wait(failed), silent = TRUE), "try-error"),
          native_readable(failed_fd))

# A borrowed descriptor lasts exactly as long as its future.
rm(done, queued, slow, failed)
invisible(gc())
stopifnot(!file.exists(file.path("/proc/self/fd", fd)))
cat("Per-future descriptors signal all terminal states independently\n")
