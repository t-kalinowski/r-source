# Run the same work in the session, all on one worker, and on five.
# Timing includes waiting and collecting results. No other jobs should run.
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L, exists("mtlapply"))
options(threads = 5L, warn = 2L)
weight <- 2.5
minutes <- faithful$waiting
add <- compiler::cmpfun(function(n, delta) {
    total <- 0
    for (i in seq_len(n)) total <- total + delta
    total
})
free <- compiler::cmpfun(function(n) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    total
})
incr <- compiler::cmpfun(function(i) i + 1L)
pi_call <- function(i) {
    set.seed(i)
    x <- runif(50000)
    y <- runif(50000)
    4 * mean(x*x + y*y <= 1)
}
boot <- function(i) {
    set.seed(i)
    draw <- sample(minutes, replace = TRUE)
    mean(draw)
}
# One input can use just one worker, irrespective of pool size.
one <- function(job) {
    if (length(job) == 2L) lapply(job[[1L]], job[[2L]])
    else lapply(job[[1L]], job[[2L]], job[[3L]])
}
measure <- function(name, x, fun, ...) {
    args <- list(x, fun, ...)
    ref <- one(args)
    modes <- list(
        serial = function() lapply(x, fun, ...),
        worker = function() mtlapply(list(args), one)[[1L]],
        map = function() mtlapply(x, fun, ...))
    if (name == "pi")
        modes$futures <- function() {
            jobs <- lapply(x, function(i) background(fun, i))
            lapply(jobs, wait)
        }
    rows <- list()
    for (i in 0:15) {
        order <- if (i %% 2L) names(modes) else rev(names(modes))
        for (mode in order) {
            run <- modes[[mode]]
            invisible(gc())
            before <- thread_info()
            cpu <- proc.time()
            start <- as.numeric(Sys.time())
            actual <- run()
            elapsed <- (as.numeric(Sys.time()) - start) * 1000
            cpu <- 1000 * sum((proc.time() - cpu)[1:2])
            after <- thread_info()
            stopifnot(identical(ref, actual))
            if (!i) next
            rows[[length(rows) + 1L]] <- data.frame(
                name, mode, i, elapsed, cpu,
                requests = after$requests - before$requests,
                session = after$session_requests - before$session_requests,
                park_ms = 1000 * (after$park_seconds - before$park_seconds),
                gc_ms = 1000 * (after$gc_pause_seconds - before$gc_pause_seconds),
                native_ms = 1000 * (after$native_pause_seconds - before$native_pause_seconds))
        }
    }
    do.call(rbind, rows)
}
sizes <- rep(52428L, 60L)
d <- rbind(measure("pi", 1:60, pi_call),
           measure("bootstrap", 1:200, boot),
           measure("argument", sizes, add, weight),
           measure("lookup", sizes, free),
           measure("uneven", c(sizes, rep(100L, 1140L)), add, weight),
           measure("tiny", 1:200, incr),
           measure("identity", 1:200, identity))
write.csv(d, args[[1L]], row.names = FALSE)
print(aggregate(. ~ name + mode, d, median), row.names = FALSE, digits = 5)
