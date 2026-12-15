options(threads = 2L, warn = 2)

# A borrowed result already belongs to this session, even if it is a
# reference object. No worker pages should survive an identity call.
echo <- function(value) value
env <- new.env(parent = emptyenv())
f <- background(echo, env)
stopifnot(identical(wait(f), env))
info <- thread_info(f)
stopifnot(info[["direct"]] == 1, info[["adopted_bytes"]] == 0,
          info[["adopted_pages"]] == 0, info[["lookups"]] == 0)

# Keep more cells than the worker nursery can hold. Only one scalar
# escapes. Dead temporaries in the same size class cannot keep pages alive.
scalar <- function(n) {
    chain <- NULL
    for (i in seq_len(n)) chain <- list(i, chain)
    n + 1L
}
calls <- lapply(1:2, function(i) background(scalar, 75000L))
for (f in calls) {
    stopifnot(identical(wait(f), 75001L))
    info <- thread_info(f)
    stopifnot(info[["collections"]] > 0, info[["lookups"]] > 0,
              info[["adopted_pages"]] == 1, info[["adopted_bytes"]] == 8192)
}

# A large vector is one separate allocation. Its payload is reused by
# the session and survives the loss of the future.
x <- rep(1.5, 2^18)
twice <- function(x) x + x
f <- background(twice, x)
out <- wait(f)
info <- thread_info(f)
stopifnot(info[["adopted_pages"]] == 0,
          info[["adopted_bytes"]] >= 8 * length(x),
          info[["adopted_bytes"]] < 8 * length(x) + 1024)
rm(f)
invisible(gc())
stopifnot(identical(out, x + x))
cat("Worker collections and transfer of surviving allocations passed\n")
