# Shorter versions of the five serial cases in ../../baseline.R. Use
# 60 equal calls so each worker count can divide the work evenly.
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L)
width <- as.integer(args)
stopifnot(width %in% 0:5)
options(threads = max(width, 1L), warn = 2L)
one_worker <- function(x, fun) wait(background(lapply, x, fun))
run <- if (!width) lapply else if (width == 1L) one_worker else mtlapply
cases <- list(
    arithmetic_loop = function(n) {
        s <- 0
        for (i in seq_len(n)) s <- s + (i %% 97L)
        s
    },
    closures = function(n) {
        f <- function(x) { x <- as.double(x); x * x + 1 }
        sum(vapply(seq_len(n), f, numeric(1)))
    },
    allocations = function(n) {
        sum(vapply(seq_len(n), function(i) sum(rep.int(as.double(i), 64L)), numeric(1)))
    },
    vector_arithmetic = function(n) {
        x <- seq_len(n) / 1000
        sum(sin(x) * cos(x) + sqrt(x))
    },
    environment_lookup = function(n) {
        e <- new.env(parent = emptyenv())
        e$x <- 1
        s <- 0
        for (i in seq_len(n)) s <- s + e$x
        s
    }
)
sizes <- c(arithmetic_loop = 12500L, closures = 2000L, allocations = 800L,
           vector_arithmetic = 20000L, environment_lookup = 20000L)
measure <- function(name) {
    fun <- compiler::cmpfun(cases[[name]])
    n <- sizes[[name]]
    expected <- rep(list(fun(n)), 60L)
    x <- rep(n, 60L)
    elapsed <- numeric(5L)
    for (k in 0:5) {
        invisible(gc())
        start <- as.numeric(Sys.time())
        got <- run(x, fun)
        ms <- 1000 * (as.numeric(Sys.time()) - start)
        stopifnot(identical(got, expected))
        if (k) elapsed[k] <- ms
    }
    data.frame(name, n, result = expected[[1L]], sample = 1:5, ms = round(elapsed, 6))
}
results <- do.call(rbind, lapply(names(cases), measure))
info <- thread_info()
stopifnot(info$workers == width, info$pending == 0L, info$promoted_jobs == 0L)
write.csv(results, row.names = FALSE)
