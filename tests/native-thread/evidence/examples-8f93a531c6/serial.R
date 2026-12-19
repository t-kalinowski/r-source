# Measure the serial code before initializing a thread pool.
options(warn = 2L)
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
iterations <- rep(131072L, 24L)
argument <- function() lapply(iterations, add, weight)
lexical <- function() lapply(iterations, add_free)
bootstrap <- function() lapply(1:200, resample)
expected <- as.list(iterations * weight)
stopifnot(identical(argument(), expected), identical(lexical(), expected))
means <- bootstrap()
cases <- list(argument = argument, lexical = lexical, bootstrap = bootstrap)
timed <- function(i) {
    results <- list()
    for (nm in if (i %% 2L) names(cases) else rev(names(cases))) {
        fn <- cases[[nm]]
        invisible(gc())
        start <- as.numeric(Sys.time())
        value <- fn()
        ms <- 1000 * (as.numeric(Sys.time()) - start)
        stopifnot(identical(value, if (nm == "bootstrap") means else expected))
        results[[nm]] <- data.frame(iteration = i, workload = nm, ms)
    }
    do.call(rbind, results)
}
write.csv(do.call(rbind, lapply(1:5, timed)), row.names = FALSE)
