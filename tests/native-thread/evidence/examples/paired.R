# Matched builds, one session per invocation. Reverse the order in even rounds.
# Output columns are workload, input count, mode, median ms and minimum ms.
# Mode 0 uses lapply. Mode -1 puts the whole lapply call on a single worker.
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L, exists("mtlapply"))
options(warn = 2L, threads = 2L)
minutes <- faithful$waiting
boot <- compiler::cmpfun(function(i) {
    set.seed(i)
    draw <- sample(minutes, replace = TRUE)
    mean(draw)
})
pi <- compiler::cmpfun(function(i) {
    set.seed(i)
    x <- runif(4096L)
    y <- runif(4096L)
    4 * mean(x*x + y*y <= 1)
})
one_worker <- function(x, f) {
    run <- function(item) lapply(item[[1L]], item[[2L]])
    mtlapply(list(list(x, f)), run)[[1L]]
}
measure <- function(fun, n, label) {
    inputs <- seq_len(n)
    ref <- lapply(inputs, fun)
    methods <- c(0L, -1L, 2L, 5L)
    if (as.integer(args[1L]) %% 2L == 0L) methods <- rev(methods)
    for (w in methods) {
        options(threads = if (w == -1L) 2L else max(w, 1L))
        run <- if (w == -1L) one_worker else if (w == 0L) lapply else mtlapply
        stopifnot(identical(run(inputs, fun), ref))
        times <- numeric(12L)
        for (i in seq_along(times)) {
            if (i %% 4L == 1L) invisible(gc())
            t <- as.numeric(Sys.time())
            out <- run(inputs, fun)
            times[i] <- 1000 * (as.numeric(Sys.time()) - t)
            stopifnot(identical(out, ref))
        }
        cat(label, n, w, sprintf("%.4f", median(times)),
            sprintf("%.4f", min(times)), "\n")
    }
}
measure(boot, 200L, "boot")
measure(boot, 2000L, "boot")
measure(pi, 60L, "pi")
