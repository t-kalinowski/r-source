options(threads = 1L, warn = 2)
# A direct call uses the same loader and diagnostics as ordinary R.
direct <- function() lazyLoadDBfetch(c(0L, 1L), "not-a-database", FALSE, identity)
deferred <- function() {
    delayedAssign("fake", lazyLoadDBfetch(c(0L, 1L), "not-a-database", FALSE, identity))
    fake
}
for (fun in list(direct, deferred, compiler::cmpfun(direct), compiler::cmpfun(deferred))) {
    expected <- tryCatch(fun(), error = conditionMessage)
    job <- background(fun())
    err <- tryCatch(wait(job), error = identity)
    stopifnot(inherits(err, "thread_error"), identical(conditionMessage(err), expected),
              thread_info(job)[["exclusive"]] == 1)
}
# Use previously untouched package functions after GC and cancellation.
f <- background(repeat {})
while (thread_status(f) == "queued") {}
stopifnot(cancel(f), inherits(try(wait(f), silent = TRUE), "try-error"))
for (i in 1:3) {
    f <- background({
        gc()
        stats::setNames(c(stats::sd(1:10), mean(1:10)), c("sd", "mean"))
    })
    stopifnot(identical(wait(f), c(sd = sd(1:10), mean = mean(1:10))))
}
cat("Lazy resolution, GC and database errors passed\n")
