options(threads = 2L, warn = 2)
# Scalar jobs and results should require only a small descriptor graph.
f <- background(42L, envir = baseenv())
stopifnot(identical(wait(f), 42L))
bytes <- thread_info(f)
stopifnot(bytes[["input_snapshot_bytes"]] < 2048,
          bytes[["result_snapshot_bytes"]] < 2048)

# Exercise graph growth and alias identity across reallocations.
a <- new.env(parent = baseenv())
a$x <- 42L
v <- lapply(1:1000, function(i) list(value = i, env = a))
x <- wait(background(v))
stopifnot(identical(vapply(x, function(x) x$value, 0L), 1:1000),
          all(vapply(x, function(item) identical(item$env, x[[1L]]$env), FALSE)), x[[1000L]]$env$x == 42L)
cat("Scalar descriptor size and growing graph identity passed\n")
