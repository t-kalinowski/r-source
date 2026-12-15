options(threads = 2L, warn = 2)

# A list of plain scalar values needs one payload plus a bounded amount of
# metadata, in either direction. Preserve the exact bits and storage mode.
check <- function(values, size) {
    items <- as.list(rep(values, length.out = 32768L))
    future <- background(items)
    stopifnot(identical(wait(future), items))
    info <- thread_info(future)
    budget <- length(items) * size + 16384L
    stopifnot(info[["input_snapshot_bytes"]] < budget,
              info[["result_snapshot_bytes"]] < budget,
              identical(mtlapply(items, identity), items))
}
check(c(1L, NA_integer_, -1L), 4L)
check(c(1, -0, NA_real_, NaN, Inf), 8L)
check(c(TRUE, FALSE, NA), 4L)
check(c(1+3i, NA_complex_, complex(real = NaN, imaginary = -Inf)), 16L)
check(as.raw(0:255), 1L)

# A single non-scalar or attributed element must retain its representation.
x <- as.list(1:128)
for (item in list(NULL, 8, c(a = 12L), 1:2, factor("a"), as.Date("2025-01-01"))) {
    x[128L] <- list(item)
    stopifnot(identical(wait(background(x)), x),
              identical(mtlapply(x, identity), x))
}

# Crossing the graph's general node limit should still work for this map.
xs <- as.list(1:1000000)
stopifnot(identical(mtlapply(xs, identity), xs))
cat("Compact scalar list capture, range mapping and result transfer passed\n")
