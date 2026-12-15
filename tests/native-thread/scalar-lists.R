options(threads = 2L, warn = 2)
library(threadpolicy)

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

# Reading two distant elements should not restore every scalar on either
# heap. Use a single worker so the before and after counts are comparable.
options(threads = 1L)
n <- 262144L
items <- as.list(seq_len(n))
used <- function() gc()[, "used"]
before <- wait(background(used()))
growth <- wait(background({
    stopifnot(items[[1L]] == 1L, items[[n]] == n)
    used() - before
}))
stopifnot(all(growth < n / 8))
job <- background({ stopifnot(items[[n]] == n); items })
stopifnot(wait_any(list(job)) == 1L,
          thread_info(job)[["result_snapshot_bytes"]] < 16384L)
before <- used()
view <- wait(job)
again <- background(view)
rm(job)
invisible(gc())
thread_poll()
stopifnot(view[[1L]] == 1L, view[[n]] == n, all(used() - before < n / 8),
          thread_info(again)[["input_snapshot_bytes"]] < 16384L,
          identical(wait(again), items))

# Cached elements remain private across duplicates, vector writes,
# worker reuse and live dependencies.
alias <- view
view[[n]][1L] <- -1L
view[[1L]] <- "new"
child <- background({
    x <- wait(again)
    y <- x
    y[[1L]] <- 0L
    y[[n]] <- 42L
    gc()
    c(x[[1L]], x[[n]], y[[1L]], y[[n]])
})
stopifnot(identical(wait(child), c(1L, n, 0L, 42L)),
          identical(alias, items), view[[n]] == -1L, view[[1L]] == "new")
repeat_read <- background(alias[[n]])
stopifnot(identical(wait(repeat_read), n),
          thread_info(repeat_read)[["input_snapshot_bytes"]] < 16384L)
fresh <- wait(background(items))
before <- used()
copy <- background(fresh[[1L]], shared = FALSE)
stopifnot(wait(copy) == 1L, all(used() - before < n / 8),
          thread_info(copy)[["input_shared_bytes"]] == 0,
          thread_info(copy)[["input_snapshot_bytes"]] >= 4 * n)

# A native package may have modified an extracted scalar in the caller's
# cache. An existing snapshot stays immutable. A new one sees the write.
contents <- as.list(as.double(seq_len(257L)))
observed <- wait(background(contents))
previous <- background(observed)
native_mutate(observed[[257L]], 42)
stopifnot(observed[[257L]] == 42,
          identical(wait(previous), contents),
          identical(wait(background(observed)), observed))
names(observed) <- as.character(seq_along(observed))
stopifnot(identical(unserialize(serialize(observed, NULL)), observed))
options(threads = 2L)

# Assembling ordered batches must not unpack every result on the caller.
# A fresh downstream job can reuse the joined payload.
before <- used()
mapped <- mtlapply(items, function(i) i + 1L)
stopifnot(mapped[[1L]] == 2L, mapped[[n]] == n + 1L,
          all(used() - before < n / 8))
next_job <- background(mapped[[n]])
stopifnot(wait(next_job) == n + 1L,
          thread_info(next_job)[["input_shared_bytes"]] == n * 4,
          thread_info(next_job)[["input_snapshot_bytes"]] < 16384L)
mapped[[n]] <- 0L
stopifnot(wait(next_job) == n + 1L, mapped[[n]] == 0L)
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

# Crossing the graph's general node limit should still work for this map.
xs <- as.list(1:1000000)
stopifnot(identical(mtlapply(xs, identity), xs))
cat("Compact scalar list capture, range mapping and result transfer passed\n")
