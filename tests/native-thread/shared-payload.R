options(warn = 2, threads = 2L)
x <- rep(1, 2000000L)
f <- background(x)
y <- wait(f)
info <- thread_info(f)
stopifnot(identical(y, x), info[["input_shared_bytes"]] >= 16000000,
          info[["result_shared_bytes"]] >= 16000000,
          info[["input_snapshot_bytes"]] < 1000000,
          info[["result_snapshot_bytes"]] < 1000000)
# Ordinary modifications keep both values independent through copy-on-modify.
y[[1L]] <- 7
stopifnot(x[[1L]] == 1, y[[1L]] == 7)
x[[2L]] <- 9
stopifnot(x[[2L]] == 9, y[[2L]] == 1)
cat("Shared payload/COW checks passed\n")
print(info)
