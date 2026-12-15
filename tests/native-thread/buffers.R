options(threads = 2L, warn = 2)
library(threadpolicy)

# Two jobs share the same two payloads. Only x survives in a result.
x <- rep(11, 250000L)
y <- rep(12, 500000L)
start <- thread_info()
a <- background({ stopifnot(y[1L] == 12); x })
b <- background({ stopifnot(y[2L] == 12); list(x, x) })
c <- then(a, function(value) value)
stopifnot(identical(wait(a), x), identical(wait(b), list(x, x)),
          identical(wait(c), x))
z <- wait(c)
d <- background(z)
stopifnot(identical(wait(d), x))
before <- thread_info()
stopifnot(is.double(before$pinned_bytes), is.double(before$detached_bytes),
          before$pinned_bytes >= length(x) * 8,
          before$pinned_bytes <= (length(x) + length(y)) * 8)

# Before this untrusted native write, finished workers collect dead input
# views. No surviving result should retain y or need a second copy of x.
native_mutate(x, 99)
after <- thread_info()
stopifnot(after$pinned_bytes == 0,
          after$detached_bytes - start$detached_bytes == length(x) * 8,
          x[1L] == 99, z[1L] == 11, wait(a)[1L] == 11,
          wait(b)[[2L]][1L] == 11, wait(d)[1L] == 11)

# The same main SEXP can be borrowed again after its earlier detachment.
e <- background(x)
stopifnot(wait(e)[1L] == 99)
native_mutate(x, 100)
stopifnot(wait(e)[1L] == 99, z[1L] == 11,
          thread_info()$detached_bytes - after$detached_bytes == length(x) * 8)

# A view may outlive every task record. Repeated forwarding must need
# neither the old task graphs nor the previous interpreter's headers.
for (i in 1:100) z <- wait(background(z))
rm(a, b, c, d, e, x, y)
for (i in 1:3) {
    gc()
    thread_poll()
    stopifnot(identical(z, rep(11, 250000L)))
}
z[1] <- 7
stopifnot(z[1] == 7, z[2] == 11)

# A native caller can also materialize a returned view before the next
# submission. Mutating the view must respect that new reader.
m <- wait(background(rep(3, 10000L)))
native_mutate(m, 4)
gc()
g <- background(m)
m[1] <- 5
stopifnot(m[1] == 5, wait(g)[1] == 4)
cat("Per-buffer leases, detachment and forwarding passed\n")
