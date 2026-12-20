options(threads = 2L, warn = 2)

# Preserve exact bits and storage mode across a future and a parallel map.
check <- function(values) {
    items <- as.list(rep(values, length.out = 32768L))
    future <- background(items)
    stopifnot(identical(wait(future), items))
    stopifnot(thread_info(future)[["adopted_bytes"]] == 0,
              identical(mtlapply(items, identity), items))
}
check(c(1L, NA_integer_, -1L))
check(c(1, -0, NA_real_, NaN, Inf))
check(c(TRUE, FALSE, NA))
check(c(1+3i, NA_complex_, complex(real = NaN, imaginary = -Inf)))
check(as.raw(0:255))

# Forward a long result and modify the caller's list. A second wait
# on the future still returns the original value.
n <- 262144L
items <- as.list(seq_len(n))
job <- background({ stopifnot(items[[1L]] == 1L, items[[n]] == n); items })
out <- wait(job)
stopifnot(thread_info(job)[["adopted_bytes"]] == 0,
          thread_info(job)[["peak_heap_bytes"]] < n * .Machine$sizeof.pointer)
out[[1L]] <- 0L
invisible(gc())
stopifnot(identical(wait(job), items), out[[1L]] == 0L)

ids <- setNames(1:1025, rep(c("a", NA, "b"), length.out = 1025L))
for (fun in list(identity, function(i) if (i <= 129L) i else as.double(i),
                 function(i) if (i <= 1000L) i else NULL)) {
    stopifnot(identical(mtlapply(ids, fun), lapply(ids, fun)))
}

# A single non-scalar or attributed element must retain its representation.
x <- as.list(1:128)
for (item in list(NULL, 8, c(a = 12L), 1:2, factor("a"), as.Date("2025-01-01"))) {
    x[128L] <- list(item)
    stopifnot(identical(wait(background(x)), x),
              identical(mtlapply(x, identity), x))
}

# All worker pages must remain valid through a large result.
xs <- as.list(1:1000000)
stopifnot(identical(mtlapply(xs, identity), xs))
cat("Scalar list values, forwarding and large maps passed\n")
