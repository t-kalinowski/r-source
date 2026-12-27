# Use a fresh session. A serial map registers its arguments before
# the first worker exists. A child can then request an argument.
dll <- normalizePath(Sys.getenv("EXPECTED_LIBR"), mustWork = TRUE)
stopifnot(any(endsWith(readLines("/proc/self/maps"), dll)))
options(threads = 1L, warn = 2L)
thread_poll()
stopifnot(thread_info()$workers == 0L)
calls <- 0L
visit <- function(i, x) {
    if (i == 1L) stopifnot(thread_info()$workers == 0L)
    wait(background(x + i))
}
answer <- mtlapply(1:2, visit, x = {
    calls <- calls + 1L
    invisible(gc())
    wait(background(40L))
})
thread_poll()
stopifnot(identical(answer, list(41L, 42L)), calls == 1L,
          thread_info()$workers == 1L, thread_info()$pending == 0L)
options(threads = 2L)
stopifnot(identical(mtlapply(1:2, identity), as.list(1:2)),
          thread_info()$workers == 2L)
cat("A serial map registered its arguments before the first worker started\n")
