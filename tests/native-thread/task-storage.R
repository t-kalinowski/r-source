options(threads = 1L, warn = 2)
x <- rep(2, 1000000L)
# Keep work available continuously. The last job occupies the worker after
# all the reads. Its idle GC cannot be responsible for releasing an input.
gate <- background(repeat {})
while (thread_status(gate) == "queued") {}
a <- background(sum(x))
b <- background({ sum(x); stop("after reading") })
c <- background(sum(x), shared = FALSE)
d <- background({ sum(x); stop("after copying") }, shared = FALSE)
busy <- background(repeat {})
stopifnot(thread_info()$pinned_bytes == 8 * length(x), cancel(gate))
stopifnot(identical(wait(a), 2000000), inherits(try(wait(b), silent = TRUE), "try-error"),
          identical(wait(c), 2000000), inherits(try(wait(d), silent = TRUE), "try-error"))
while (thread_status(busy) == "queued") {}
thread_poll()
info <- thread_info()
stopifnot(identical(info$pinned_bytes, 0), identical(info$snapshot_bytes, 0),
          thread_status(busy) == "running", cancel(busy))
stopifnot(inherits(try(wait(busy), silent = TRUE), "try-error"))

# A forwarded value must continue to own its storage after the worker
# scope closes and both the predecessor and continuation are finalized.
f <- background(x, shared = FALSE)
g <- then(f, function(y) { gc(); list(y, y) })
z <- wait(g)
rm(f, g)
gc()
thread_poll()
stopifnot(identical(z, list(x, x)), thread_info()$snapshot_bytes == 8 * length(x))
rm(z)
gc()
thread_poll()
stopifnot(identical(wait(background(42L)), 42L))
thread_poll()
stopifnot(identical(thread_info()$snapshot_bytes, 0))
cat("Task-scoped input lifetime and transferred storage passed\n")
