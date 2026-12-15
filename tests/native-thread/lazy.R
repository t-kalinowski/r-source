options(threads = 1L, warn = 2)
# Neither a direct fetch nor an ordinary user promise can pose as a lazy
# binding installed by the worker's bootstrap code.
direct <- function() lazyLoadDBfetch(c(0L, 1L), "not-a-database", FALSE, identity)
deferred <- function() {
    delayedAssign("fake", lazyLoadDBfetch(c(0L, 1L), "not-a-database", FALSE, identity))
    fake
}
for (fun in list(direct, deferred, compiler::cmpfun(direct), compiler::cmpfun(deferred))) {
    err <- try(wait(background(fun())), silent = TRUE)
    stopifnot(inherits(err, "try-error"), grepl("trusted lazy binding", err, fixed = TRUE))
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
