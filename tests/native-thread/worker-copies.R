options(threads = 1L, warn = 2)
x <- rep(1.5, 10000L)
gate <- background(repeat {})
while (thread_status(gate) == "queued") {}
read <- background(sum(x))
stopifnot(is.na(thread_info(read)[["worker_copy_bytes"]]), cancel(gate))
stopifnot(identical(wait(read), sum(x)),
          thread_info(read)[["worker_copy_bytes"]] == 0)

# The first modification of a borrowed input creates a private vector.
# Subsequent writes use that local vector.
write <- background({
    y <- x
    y[1] <- 10
    y[2] <- 11
    y
})
stopifnot(identical(wait(write)[1:3], c(10, 11, 1.5)),
          identical(x[1:3], rep(1.5, 3L)),
          thread_info(write)[["worker_copy_bytes"]] == 8 * length(x))
forward <- then(write, function(value) list(value, value))
stopifnot(identical(wait(forward), list(wait(write), wait(write))),
          thread_info(forward)[["worker_copy_bytes"]] == 0)
cat("Worker materialization counters and private writes passed\n")
