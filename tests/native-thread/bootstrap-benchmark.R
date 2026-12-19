# Run in a fresh Rscript for each width. Zero selects ordinary lapply.
args <- commandArgs(trailingOnly = TRUE)
stopifnot(length(args) == 2L)
width <- as.integer(args[1L])
runs <- as.integer(args[2L])
stopifnot(width >= 0L, runs > 0L)
options(threads = max(1L, width), threads.direct = TRUE, warn = 2)
map <- if (width) mtlapply else lapply
minutes <- faithful$waiting
cases <- list(
    identity = identity,
    seed = function(i) { set.seed(i); i },
    sample = function(i) {
        set.seed(i)
        sample(minutes, replace = TRUE)[1L]
    },
    mean = function(i) mean(minutes),
    mean_default = function(i) mean.default(minutes),
    bootstrap = function(i) {
        set.seed(i)
        draw <- sample(minutes, replace = TRUE)
        mean(draw)
    },
    bootstrap_default = function(i) {
        set.seed(i)
        draw <- sample(minutes, replace = TRUE)
        mean.default(draw)
    }
)
inputs <- 1:200
expected <- lapply(cases, function(f) lapply(inputs, f))
stopifnot(identical(expected$bootstrap, expected$bootstrap_default))
for (name in names(cases))
    stopifnot(identical(map(inputs, cases[[name]]), expected[[name]]))

measure <- function(name, iteration) {
    f <- cases[[name]]
    invisible(gc())
    before <- thread_info()
    start <- as.numeric(Sys.time())
    result <- map(inputs, f)
    ms <- (as.numeric(Sys.time()) - start) * 1000
    after <- thread_info()
    stopifnot(identical(result, expected[[name]]))
    data.frame(case = name, workers = width, iteration, ms,
               requests = after$requests - before$requests,
               session_requests = after$session_requests - before$session_requests,
               gc_ms = 1000 * (after$gc_pause_seconds - before$gc_pause_seconds),
               native_ms = 1000 * (after$native_pause_seconds - before$native_pause_seconds))
}

rows <- vector("list", runs * length(cases))
k <- 0L
for (iteration in seq_len(runs)) {
    cases_to_run <- if (iteration %% 2L) names(cases) else rev(names(cases))
    for (name in cases_to_run) {
        k <- k + 1L
        rows[[k]] <- measure(name, iteration)
    }
}
write.csv(do.call(rbind, rows), row.names = FALSE)
