options(warn = 2, threads = 2L)
library(threadpolicy)

# Establish that the fixture really mutates raw memory, without copy-on-modify.
x <- rep(1, 10000L)
native_mutate(x, 2)
stopifnot(x[[1L]] == 2)

# A package built with stock R can request read-only and writable pointers
# in either order. A retained continuation still sees the original input.
f <- background(rep(3, 10000L))
x <- wait(f)
next_value <- then(f, identity)
native_mutate(x, 4)
stopifnot(x[1L] == 4, identical(wait(next_value), rep(3, 10000L)))

# A submission from a native callback takes a detached snapshot.
nested <- native_callback(function() background(1 + 2))
stopifnot(identical(wait(nested), 3), thread_info(nested)[["input_shared_bytes"]] == 0)
# Error unwinding must restore the callback depth.
stopifnot(identical(wait(background(6 * 7)), 42))

# A native write cannot proceed while a worker can read the original
# storage. The worker can resume on detached input before it finishes.
x <- rep(1, 2000000L)
f <- background({
    n <- 0
    for (i in seq_len(3000000L)) n <- n + (i %% 7L)
    sum(x)
})
while (thread_status(f) == "queued") {}
native_mutate(x, 99)
stopifnot(thread_info()$pinned_bytes == 0, x[[1L]] == 99,
          identical(wait(f), 2000000))

# Ordinary main evaluation, copy-on-modify and GC continue during work.
x <- rep(3, 2000000L)
f <- background({
    values <- lapply(seq_len(5000L), function(i) rep.int(as.double(i), 64L))
    n <- 0
    for (i in seq_len(2000000L)) n <- n + (i %% 7L)
    gc()
    sum(x) + sum(values[[5000L]])
})
x[[1L]] <- 101
for (i in seq_len(10L)) {
    local_values <- lapply(seq_len(1000L), function(j) rep.int(j, 32L))
    gc()
    stopifnot(local_values[[1000L]][[1L]] == 1000L)
}
stopifnot(identical(wait(f), 6320000), x[[1L]] == 101)

# Error paths in ordinary native code do not poison future submissions.
bad <- tryCatch(native_callback(function() stop("native unwind test")), error = identity)
stopifnot(inherits(bad, "error"))
stopifnot(identical(wait(background(21 * 2)), 42))
cat("Native callback policy and overlapping main/worker GC tests passed\n")
