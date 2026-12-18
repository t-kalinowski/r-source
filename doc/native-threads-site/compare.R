# Run with the native threads build. Both columns use the same R executable.
# Edit the number of threads to compare pool sizes on your machine.
options(threads = 4L)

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

# Warm up once and time five repetitions. Check every answer outside the timer.
measure <- function(map) {
    loops <- lexical <- small <- numeric(6)
    sizes <- rep(131072L, 24L)
    for (k in seq_along(loops)) {
        loops[k] <- system.time(result <- map(sizes, add, weight))[["elapsed"]]
        stopifnot(identical(result, rep(list(327680), 24L)))
        lexical[k] <- system.time(result <- map(sizes, add_free))[["elapsed"]]
        stopifnot(identical(result, rep(list(327680), 24L)))
        small[k] <- system.time({
            for (j in 1:40) result <- map(1:200, increment)
        })[["elapsed"]]
        stopifnot(identical(result, as.list(2:201)))
    }
    1000 * c("Compiled loops" = median(loops[-1L]),
             "Free variable" = median(lexical[-1L]),
             "Small maps" = median(small[-1L]))
}

times <- cbind(lapply = measure(lapply), mtlapply = measure(mtlapply))
cat("Median elapsed time in milliseconds with", thread_info()$workers, "workers\n")
print(times)
