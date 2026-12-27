# Count writer announcements during public calls. gc.time marks the regions.
dll <- normalizePath(Sys.getenv("EXPECTED_LIBR"), mustWork = TRUE)
stopifnot(any(endsWith(readLines("/proc/self/maps"), dll)))
options(threads = 1L, warn = 2L)
invisible(compiler::enableJIT(0L))
z <- 5L
plain <- function(x) x
consume <- compiler::cmpfun(plain)
invoke <- compiler::cmpfun(function() {
    i <- 5L
    consume(i)
})
tiny <- compiler::cmpfun(function() lapply(1:2, identity))
stopifnot(identical(plain(z), z), identical(invoke(), z),
          identical(tiny(), list(1L, 2L)))
measure <- function() {
    invisible(gc.time(FALSE))
    a <- plain(z)
    invisible(gc.time(FALSE))
    invisible(gc.time(FALSE))
    b <- invoke()
    invisible(gc.time(FALSE))
    invisible(gc.time(FALSE))
    c <- tiny()
    invisible(gc.time(FALSE))
    stopifnot(identical(a, z), identical(b, z), identical(c, list(1L, 2L)))
}
measure()
released <- FALSE
reader <- compiler::cmpfun(function() {
    n <- 0
    while (!released) n <- n + 1
    n
})
job <- background(reader)
initial <- thread_info(job)[["lookups"]]
while (!resolved(job) && thread_info(job)[["lookups"]] <= initial) thread_poll()
stopifnot(thread_info()$pending == 1L)
measure()
released <- TRUE
stopifnot(wait(job) > 0, thread_info()$pending == 0L)
cat("Verified all six call regions.\n")
