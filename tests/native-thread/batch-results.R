options(threads = 3L, warn = 2)
library(threadpolicy)

# Use a compact input and an uneven final batch. Joining the scalar
# outputs must keep their storage in the workers. Drop every task record
# and collect in both interpreters before touching the result.
n <- 65539L
ids <- seq_len(n)
stride <- ceiling(n / 12)
indices <- c(1L, 256L, 257L, stride, stride + 1L, 11L * stride, n)
collect <- function() {
    invisible(gc())
    thread_poll()
    thread_info()
}
for (fun in list(identity, as.double, as.complex, function(i) i %% 2L == 1L,
                 function(i) as.raw(i %% 256L))) {
    x <- mtlapply(ids, fun)
    info <- collect()
    stopifnot(info$live_tasks == 0L, info$snapshot_bytes == 0)
    reference <- lapply(ids, fun)
    stopifnot(identical(x[indices], reference[indices]))
    forwarded <- background({ gc(); x })
    snapshot <- background(x, shared = FALSE)
    stopifnot(thread_info(forwarded)[["input_snapshot_bytes"]] < 16384L,
              thread_info(forwarded)[["input_shared_bytes"]] >= n,
              thread_info(snapshot)[["input_shared_bytes"]] == 0,
              thread_info(snapshot)[["input_snapshot_bytes"]] >= n)
    y <- wait(forwarded)
    z <- wait(snapshot)
    rm(x, forwarded, snapshot)
    invisible(collect())
    stopifnot(identical(y, reference), identical(z, reference))
    y[[n]] <- "local"
    stopifnot(identical(z, reference))
    rm(y, z)
    stopifnot(collect()$snapshot_bytes == 0)
}

# A native write to a scalar extracted near a batch boundary must be
# visible to new submissions without changing a previously forwarded view.
x <- mtlapply(ids, as.double)
element <- x[[stride + 1L]]
prior <- background(x)
native_mutate(element, -1)
stopifnot(x[[stride + 1L]] == -1,
          wait(prior)[[stride + 1L]] == stride + 1L,
          identical(wait(background(x)), x))
cat("Joined batch storage, forwarding, private writes and release passed\n")
