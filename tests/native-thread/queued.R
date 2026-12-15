options(threads = 1L, warn = 2)
library(threadpolicy)

# An input already owned by a worker cannot be modified through a raw
# pointer to main-heap storage. Keep that worker busy indefinitely.
worker_value <- wait(background(rep(1, 10000L)))
busy <- background({ sum(worker_value); repeat {} })
while (thread_status(busy) == "queued") {}
stopifnot(thread_status(busy) == "running")

# With the only worker busy, the native call must detach the queued
# reader's input before proceeding. Waiting for that job would deadlock.
x <- rep(3, 50000L)
queued <- background(x)
child <- then(queued, function(input) input[1])
stopifnot(thread_status(queued) == "queued", thread_status(child) == "queued")
native_mutate(x, 4)
stopifnot(x[1] == 4, thread_info()$pinned_bytes == 0,
          thread_status(queued) == "queued", thread_status(child) == "queued",
          native_callback(function() cancel(busy)))
stopifnot(inherits(try(wait(busy), silent = TRUE), "try-error"),
          wait(queued)[1] == 3, wait(child) == 3)

# When the predecessor returns a scalar, its completed read no longer
# prevents a continuation from being cancelled inside a callback.
total <- background(sum(x))
stopifnot(wait(total) == sum(x))
slow <- then(total, function(n) { force(n); repeat {} })
while (thread_status(slow) == "queued") {}
other <- background(x)
native_mutate(x, 5)
stopifnot(native_callback(function() cancel(slow)),
          inherits(try(wait(slow), silent = TRUE), "try-error"),
          wait(other)[1L] == 4, x[1] == 5)
cat("Queued reader detachment and private continuations passed\n")
