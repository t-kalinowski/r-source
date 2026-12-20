options(threads = 1L, warn = 2)
# User code cannot invoke the session's lazy database loader.
direct <- function() lazyLoadDBfetch(c(0L, 1L), "not-a-database", FALSE, identity)
deferred <- function() {
    delayedAssign("fake", lazyLoadDBfetch(c(0L, 1L), "not-a-database", FALSE, identity))
    fake
}
for (fun in list(direct, deferred, compiler::cmpfun(direct), compiler::cmpfun(deferred))) {
    err <- try(wait(background(fun())), silent = TRUE)
    stopifnot(inherits(err, "try-error"), grepl("'lazyLoadDBfetch' is not supported", err, fixed = TRUE))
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
cat("Trusted lazy resolution, GC and rejected user database access passed\n")
