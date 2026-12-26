options(threads = 2L, warn = 2)

# A borrowed result keeps its identity across the call.
echo <- function(value) value
env <- new.env(parent = emptyenv())
f <- background(echo, env)
stopifnot(identical(wait(f), env))
info <- thread_info(f)
stopifnot(!any(c("adopted_bytes", "adopted_pages") %in% names(info)),
          info[["lookups"]] == 0)

# Keep more cells than the worker nursery can hold. Only one scalar
# escapes. The shared collector must reclaim the temporary chains even
# while the caller keeps both futures.
scalar <- function(n) {
    chain <- NULL
    for (i in seq_len(n)) chain <- list(i, chain)
    n + 1L
}
before <- gc()["Ncells", "used"]
calls <- lapply(1:2, function(i) background(scalar, 75000L))
for (f in calls) {
    stopifnot(identical(wait(f), 75001L))
    info <- thread_info(f)
    stopifnot(info[["collections"]] > 0, info[["lookups"]] > 0,
              info[["peak_heap_bytes"]] >= 75000L * .Machine$sizeof.pointer)
}
stopifnot(gc()["Ncells", "used"] - before < 75000L)

# A large vector is one separate allocation. Its payload is reused by
# the session and survives the loss of the future.
x <- rep(1.5, 2^18)
twice <- function(x) x + x
f <- background(twice, x)
out <- wait(f)
info <- thread_info(f)
stopifnot(info[["peak_heap_bytes"]] >= 8 * length(x),
          info[["peak_heap_bytes"]] < 2 * 8 * length(x))
rm(f)
invisible(gc())
stopifnot(identical(out, x + x))
cat("Worker allocation, publication and reclamation passed\n")
