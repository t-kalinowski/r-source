library(threadpolicy)
options(threads = 2L, warn = 2)

# The native frame can keep a writable pointer and mutate the input as soon
# as background() returns. Detached capture may not borrow even through a view.
x <- rep(3, 100000L)
f <- native_callback(function() background(x, shared = FALSE))
automatic <- native_callback(function() background(x))
stopifnot(thread_info(automatic)[["input_shared_bytes"]] == 0,
          thread_info(automatic)[["input_snapshot_bytes"]] >= 8 * length(x))
mapped <- native_callback(function() mtlapply(1:8, function(i) i + 1L))
stopifnot(identical(mapped, as.list(2:9)))
native_mutate(x, 42)
stopifnot(x[[1L]] == 42, thread_info(f)[["input_shared_bytes"]] == 0,
          thread_info(f)[["input_snapshot_bytes"]] >= 800000,
          identical(wait(f), rep(3, 100000L)),
          identical(wait(automatic), rep(3, 100000L)))
y <- wait(f)
g <- native_callback(function() background(y, shared = FALSE))
native_mutate(y, 11)
stopifnot(y[[1L]] == 11, thread_info(g)[["input_shared_bytes"]] == 0,
          identical(wait(g), rep(3, 100000L)))

# No duration guesses. An infinite task cannot finish until the main
# interpreter re-enters R from a second native callback to cancel it.
slow <- native_callback(function() background({ sum(x); repeat {} }, shared = FALSE))
while (thread_status(slow) == "queued") {}
stopifnot(thread_status(slow) == "running")
h <- native_callback(function() then(g, function(z) sum(z) + 1))
stopifnot(identical(wait(h), 300001), !resolved(slow))
# A simultaneous borrowed input still needs protection at the native boundary.
reader <- background(x)
while (thread_status(reader) == "queued") {}
native_mutate(x, 77)
stopifnot(thread_info()$pinned_bytes == 0, wait(reader)[[1L]] == 42, x[[1L]] == 77,
          !resolved(slow), native_callback(function() cancel(slow)))
stopifnot(inherits(try(wait(slow), silent = TRUE), "try-error"),
          thread_status(slow) == "cancelled")

# No reader barrier for ordinary work without borrowed inputs either.
slow <- background(repeat {})
while (thread_status(slow) == "queued") {}
stopifnot(native_callback(function() cancel(slow)))
stopifnot(inherits(try(wait(slow), silent = TRUE), "try-error"))
cat("Detached callbacks, dependencies and independent native progress passed\n")
