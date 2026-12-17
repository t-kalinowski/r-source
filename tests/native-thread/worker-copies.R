options(threads = 1L, warn = 2)
x <- rep(1.5, 10000L)
gate <- background(repeat {})
while (thread_status(gate) == "queued") {}
read <- background(sum(x))
stopifnot(is.na(thread_info(read)[["worker_copy_bytes"]]), cancel(gate))
stopifnot(identical(wait(read), sum(x)),
          thread_info(read)[["worker_copy_bytes"]] == 0)

# Filling the columns of a new result only reads the callback values.
columns <- background(vapply(list(x, x), identity, x))
stopifnot(identical(wait(columns), cbind(x, x, deparse.level = 0L)),
          thread_info(columns)[["worker_copy_bytes"]] == 0)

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

# Dropping dimensions needs its own header, but no writable data. Both
# resulting views can later be modified without changing the other one.
m <- matrix(x, ncol = 10L)
plain <- background(list(as.double(m), m))
views <- wait(plain)
stopifnot(identical(views, list(x, m)),
          thread_info(plain)[["worker_copy_bytes"]] == 0)
views[[1]][1] <- 2
views[[2]][1] <- 3
stopifnot(views[[1]][1] == 2, views[[2]][1] == 3,
          identical(wait(plain), list(x, m)), x[1] == 1.5)
private <- background({
    vec <- as.double(m)
    vec[1] <- 5
    list(m[1], vec[1])
})
stopifnot(identical(wait(private), list(1.5, 5)),
          thread_info(private)[["worker_copy_bytes"]] == 8 * length(m))
cat("Worker materialization counters and private writes passed\n")
