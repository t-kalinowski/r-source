options(threads = 3L, warn = 2)
invisible(compiler::enableJIT(0L))
change <- compiler::cmpfun(function(x, m, a, d, i) {
    x[i] <- 47L
    m[i, 2L] <- 51L
    m[, 1L] <- x
    a[i, 2L, 1L] <- x[i]
    d$field <- x
    d[[1L]][[i]] <- 99L
    names(x) <- letters[1:4]
    attr(d, "label") <- "changed"
    list(x, m, a, d)
})
x <- c(1L, 2L, 3L, 4L)
m <- matrix(1:8, 4L)
a <- array(1:16, c(4L, 2L, 2L))
d <- list(first = x)
original <- unserialize(serialize(list(x, m, a, d), NULL))
for (i in 1:4) {
    jobs <- lapply(1:3, function(j) background(change, x, m, a, d, i))
    expected <- change(x, m, a, d, i)
    invisible(gc())
    for (job in jobs)
        stopifnot(identical(wait(job), expected),
                  thread_info(job)[["bytecode"]] == 1L)
    stopifnot(identical(list(x, m, a, d), original))
}

shared <- new.env()
shared$n <- 3L
bad <- compiler::cmpfun(function(e) { e$n <- 1L })
job <- background(bad, shared)
stopifnot(inherits(tryCatch(wait(job), error = identity), "thread_error"),
          thread_info(job)[["bytecode"]] == 1L, identical(shared$n, 3L))

# A replacement that needs only a prefix must not copy the entire input.
cut <- compiler::cmpfun(function(x) { length(x) <- 2L; x })
job <- background(cut, 1:1000000)
stopifnot(identical(wait(job), 1:2), thread_info(job)[["bytecode"]] == 1L,
          thread_info(job)[["peak_heap_bytes"]] < 1e6)

# A superassignment skips the current frame, even when it has its own x.
outer <- compiler::cmpfun(function(x) {
    old <- x
    modify <- function(x) {
        x[[2L]] <<- 99L
        x
    }
    local <- modify(7L)
    list(x, old, local)
})
job <- background(outer, x)
stopifnot(identical(wait(job), list(c(1L, 99L, 3L, 4L), 1:4, 7L)),
          thread_info(job)[["bytecode"]] == 2L, identical(x, 1:4))

forbidden <- compiler::cmpfun(function(x) { x[1L] <<- 0L })
job <- background(forbidden, 7L)
stopifnot(inherits(tryCatch(wait(job), error = identity), "thread_error"),
          thread_info(job)[["bytecode"]] == 1L, identical(x, 1:4))
cat("Compiled private replacements and shared constants passed\n")
