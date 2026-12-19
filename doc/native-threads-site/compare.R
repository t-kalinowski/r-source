# Run with the native threads build. Pass a CSV filename to save the samples.
args <- commandArgs(trailingOnly = TRUE)
stopifnot(length(args) <= 1L, exists("mtlapply"))
workers <- c(1L, 2L, 4L, 6L, 8L)

# Eight equal batches, regardless of the number of workers.
f <- function(i) {
    set.seed(i)
    x <- runif(250000)
    y <- runif(250000)
    4 * mean(x*x + y*y <= 1)
}
futures <- function(x, fun) {
    jobs <- lapply(x, function(i) background(fun, i))
    lapply(jobs, wait)
}

minutes <- faithful$waiting
resample <- function(i) {
    set.seed(i)
    draw <- sample(minutes, replace = TRUE)
    mean(draw)
}

add <- compiler::cmpfun(function(n, delta) {
    total <- 0
    for (i in seq_len(n)) total <- total + delta
    total
})
weight <- 2.5
add_free <- compiler::cmpfun(function(n) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    total
})
increment <- compiler::cmpfun(function(i) i + 1L)

# Include submission and collection. Check results outside the timer.
measure <- function(map, x, fun, ..., repeats = 1L) {
    reference <- lapply(x, fun, ...)
    elapsed <- numeric(6)
    for (k in seq_along(elapsed)) {
        invisible(gc())
        start <- as.numeric(Sys.time())
        for (j in seq_len(repeats)) result <- map(x, fun, ...)
        elapsed[k] <- 1000 * (as.numeric(Sys.time()) - start)
        stopifnot(identical(result, reference))
    }
    elapsed[-1L] # Discard the warmup.
}

# Zero denotes the lapply reference in this same executable.
benchmark <- function(n) {
    options(threads = max(1L, n))
    map <- if (n == 0L) lapply else mtlapply
    sizes <- rep(131072L, 24L)
    result <- data.frame(
        threads = n, sample = 1:5,
        pi_map = measure(map, 1:8, f),
        pi_futures = if (n) measure(futures, 1:8, f) else NA_real_,
        bootstrap = measure(map, 1:200, resample),
        loops = measure(map, sizes, add, weight),
        lexical = measure(map, sizes, add_free),
        tiny = measure(map, 1:200, increment, repeats = 40L))
    if (n) stopifnot(thread_info()$workers == n)
    result
}

samples <- do.call(rbind, lapply(c(0L, workers), benchmark))
if (length(args)) write.csv(samples, args[1L], row.names = FALSE)
times <- sapply(split(samples[-(1:2)], samples$threads), function(rows)
    vapply(rows, median, 0))
times["pi_futures", "0"] <- times["pi_map", "0"]
dimnames(times) <- list(c("Pi with mtlapply", "Pi with futures", "Bootstrap",
                          "Compiled loops", "Free variable", "Small maps"),
                        c("lapply", workers))
cat("Median elapsed time in ms by worker count (five runs after warmup)\n")
print(round(times, 2))
cat("\nSpeedup vs lapply in this R build (above 1 is faster)\n")
print(round(times[, "lapply"] / times, 2))
cat("\nAt 1, mtlapply runs in the session and futures use one worker.\n")
