# Repeat the five-worker vector case on its own, then quadruple its size.
args <- commandArgs(TRUE)
stopifnot(length(args) == 2L)
options(threads = 5L, warn = 2L)
for (e in parse(args[1L], keep.source = FALSE)) {
    if (is.call(e) && identical(e[[1L]], as.name("<-")) && identical(e[[2L]], quote(cases)))
        eval(e, .GlobalEnv)
}
f <- compiler::cmpfun(cases$vector_arithmetic)
for (n in c(20000L, 80000L)) {
    x <- rep(n, 60L)
    expected <- lapply(x, f)
    times <- numeric(12L)
    for (i in 0:12) {
        invisible(gc())
        start <- as.numeric(Sys.time())
        answer <- mtlapply(x, f)
        elapsed <- (as.numeric(Sys.time()) - start) * 1000
        if (i) times[i] <- elapsed
        stopifnot(identical(answer, expected))
    }
    cat(c(args[2L], n, round(times, 6)), sep = ",")
    cat("\n")
}
info <- thread_info()
stopifnot(info$workers == 5L, info$pending == 0L, info$promoted_jobs == 0L)
