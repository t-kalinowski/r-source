options(threads = 1L, warn = 2)

# Queue behind an occupied worker so every input lease stays live across
# the collections. Pinning must not add an R cons cell per vector.
busy <- background(repeat {}, shared = FALSE)
while (thread_status(busy) == "queued") {}
n <- 16384L
vectors <- lapply(seq_len(n), function(i) rep.int(i, 24L))
before <- gc()[1L, "used"]
job <- background(vectors)
cells <- gc()[1L, "used"] - before
stopifnot(cells < n / 8L, thread_info()$pinned_bytes == n * 24 * 4)
rm(vectors)
for (i in 1:3) invisible(gc())
stopifnot(cancel(busy))
result <- wait(job)
rm(job, busy)
invisible(gc())
thread_poll()
stopifnot(identical(vapply(result, function(x) x[[24L]], 0L), seq_len(n)),
          thread_info()$pinned_bytes == n * 24 * 4)
rm(result)
invisible(gc())
thread_poll()
stopifnot(thread_info()$pinned_bytes == 0)

# A worker's collector must trace its exported storage after the job
# graph is gone, for as long as a returned view retains the payload.
made <- background(lapply(1:1024, function(i) rep.int(i, 64L)))
views <- wait(made)
rm(made)
invisible(gc())
thread_poll()
invisible(wait(background({ gc(); gc(); TRUE })))
stopifnot(identical(vapply(views, function(x) x[[64L]], 0L), 1:1024))
cat("Independent collectors retain only live input and result leases\n")
