options(warn = 2, threads = 2L)
x <- rep(1, 2000000L)
f <- background(x)
y <- wait(f)
stopifnot(identical(y, x), thread_info(f)[["adopted_bytes"]] == 0,
          thread_info(f)[["peak_heap_bytes"]] < 8 * length(x))
# Ordinary modifications keep both values independent through copy-on-modify.
y[[1L]] <- 7
stopifnot(x[[1L]] == 1, y[[1L]] == 7)
x[[2L]] <- 9
stopifnot(x[[2L]] == 9, y[[2L]] == 1)
stopifnot(identical(wait(f)[1:2], c(1, 1)))

# Repeated writes use a worker's private copy. Forwarding its result
# to a continuation preserves aliases across collection.
write <- background({
    z <- x
    z[1L] <- 10
    z[2L] <- 11
    z
})
forward <- then(write, function(value) { gc(); list(value, value) })
out <- wait(forward)
stopifnot(identical(out, list(wait(write), wait(write))),
          identical(out[[1L]][1:3], c(10, 11, 1)),
          identical(x[1:3], c(1, 9, 1)),
          thread_info(write)[["adopted_bytes"]] >= 8 * length(x),
          thread_info(forward)[["peak_heap_bytes"]] < 8 * length(x))
out[[1L]][1] <- 12
stopifnot(out[[2L]][1] == 10, wait(write)[1] == 10)

# Dropping dimensions must leave each result independently writable.
m <- matrix(rep(1.5, 10000L), ncol = 10L)
plain <- background(list(as.double(m), m))
views <- wait(plain)
views[[1L]][1L] <- 2
views[[2L]][1L] <- 3
stopifnot(views[[1L]][1L] == 2, views[[2L]][1L] == 3,
          identical(wait(plain), list(as.double(m), m)), m[1L] == 1.5)
private <- background({
    vec <- as.double(m)
    vec[1] <- 5
    list(m[1], vec[1])
})
stopifnot(identical(wait(private), list(1.5, 5)))

# The same environment appears in the input, closure and extra argument.
ref <- new.env(parent = emptyenv())
items <- rep(list(ref), 1024L)
alias <- function(x, extra) identical(x, ref) && identical(x, extra)
stopifnot(all(unlist(mtlapply(items, alias, ref))))
cat("Shared values, aliases and independent modifications passed\n")
