# The graph for an unexpanded sequence has constant size in either direction.
options(threads = 2L, warn = 2)
for (x in list(1:2000000, 2000000:1, as.double(1:2000000),
               as.double(2000000:1), 3000000000:3002000000)) {
    f <- background(list(x, sum(x), x[[length(x)]]))
    y <- wait(f)
    info <- thread_info(f)
    stopifnot(identical(y, list(x, sum(x), x[[length(x)]])),
              info[["input_snapshot_bytes"]] < 100000,
              info[["result_snapshot_bytes"]] < 100000,
              info[["input_shared_bytes"]] == 0,
              info[["result_shared_bytes"]] == 0)
    old <- x[[1L]]
    y[[1L]][[1L]] <- -1L
    stopifnot(identical(x[[1L]], old), identical(wait(f)[[1L]], x))
}

# Reconstruct worker-created sequences, including a double sequence whose
# endpoints fit in an integer. Attributes must survive the round trip.
f <- background(as.double(2000000:1))
stopifnot(identical(wait(f), as.double(2000000:1)),
          thread_info(f)[["result_snapshot_bytes"]] < 100000)
x <- 1:2000000
attr(x, "tag") <- "sequence"
stopifnot(identical(wait(background(x)), x))
cat("Compact integer and double sequence transfers passed\n")
