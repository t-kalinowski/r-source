options(threads = 1L, warn = 2L)
invisible(compiler::enableJIT(0L))

# Every wait runs its child on the same C stack. Do not depend on the
# number of calls that fit before the interpreter signals overflow.
recurse <- function(n) {
    if (n == 0L) return(42L)
    wait(background(recurse, n - 1L))
}
for (recurse in list(recurse, compiler::cmpfun(recurse))) {
    job <- background(recurse, 4096L)
    err <- tryCatch(wait(job), CStackOverflowError = identity)
    stopifnot(inherits(err, "CStackOverflowError"), inherits(err, "thread_error"),
              identical(wait(background(recurse, 2L)), 42L))
    rm(job, err)
    invisible(gc())
    thread_poll()
    stopifnot(thread_info()$pending == 0L, thread_info()$live_tasks == 0L)
}
cat("Nested waits recover from C stack overflow and release all jobs\n")
