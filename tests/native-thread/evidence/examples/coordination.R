# Run with this fork's Rscript --vanilla and no other jobs in progress.
# Optionally pass the worker count and a CSV path to save all 15 runs.
args <- commandArgs(TRUE)
stopifnot(length(args) %in% c(0L, 2L))
workers <- if (length(args)) as.integer(args[1L]) else 4L
stopifnot(workers %in% 1:8)
options(threads = workers)

# The file paths are cache keys. This example never opens the files.
bootstrap <- function(cache_class = "boot_cache") {
    old <- options(boot.last = NULL, warn = 0L)
    on.exit(options(old))
    x <- faithful$waiting

    mtlapply(1:12, function(i, ref, cache) {
        key <- path.expand(paste0("~/boot-", i, ".rds"))
        if (!exists(key, cache, inherits = FALSE)) {
            set.seed(i)
            draw <- sample(x, replace = TRUE)
            z <- (mean(draw) - ref$mu) / ref$se
            cache[[key]] <- round(z, getOption("digits"))
        }
        options(boot.last = key)
        if (abs(cache[[key]]) > 2) warning("Extreme draw ", i)
        list(z = cache[[key]], done = length(cache))
    }, ref = {
        # Both expressions in ... run once in the caller before dispatch.
        gc()
        list(mu = mean(x), se = sd(x) / sqrt(length(x)))
    }, cache = structure(new.env(parent = emptyenv()), class = cache_class))
}

# Return just the scores. Compare S3 dispatch with a direct call to
# the default method for this particular unclassed numeric vector.
scores <- function(statistic) {
    force(statistic)
    x <- faithful$waiting
    mu <- mean(x)
    se <- sd(x) / sqrt(length(x))
    digits <- getOption("digits")
    mtlapply(1:12, function(i) {
        set.seed(i)
        draw <- sample(x, replace = TRUE)
        round((statistic(draw) - mu) / se, digits)
    })
}

# Count completed requests. Counts vary with the order in which workers
# ask for help. Pause times are elapsed seconds, summed across pauses.
counts <- function() {
    fields <- c("requests", "session_requests", "joint_collections",
                "park_seconds", "gc_pause_seconds", "native_pause_seconds")
    unlist(thread_info()[fields])
}

# Warm up the pool and load the methods before comparing the maps.
expected <- scores(mean.default)
stopifnot(identical(scores(mean), expected))
before <- counts()
result <- bootstrap()
print(counts() - before)
observed <- lapply(result, function(r) r$z)
stopifnot(identical(observed, expected))
print(data.frame(draw = seq_along(result), z = unlist(observed),
                 observed_done = vapply(result, function(r) r$done, 0)))

# Draw 7 gives a warning. Suppress its display for the repeated calls.
compare <- function(run) {
    before <- counts()
    start <- as.numeric(Sys.time())
    answer <- suppressWarnings(run())
    ms <- 1000 * (as.numeric(Sys.time()) - start)
    after <- counts()
    stopifnot(identical(answer, expected))
    c(ms = ms, after - before)
}
cached_scores <- function(cls) lapply(bootstrap(cls), function(r) r$z)
runs <- list("Classed cache" = function() cached_scores("boot_cache"),
             "Plain cache" = function() cached_scores(NULL),
             "Scores only, mean" = function() scores(mean),
             "Scores only, mean.default" = function() scores(mean.default))
for (run in runs) invisible(compare(run))
samples <- lapply(runs, function(run) t(replicate(15L, compare(run))))
print(do.call(rbind, lapply(samples, apply, 2L, median)))
if (length(args)) {
    rows <- data.frame(workers, workload = rep(names(runs), each = 15L),
                       iteration = 1:15, do.call(rbind, samples))
    write.csv(rows, args[2L], row.names = FALSE)
}

# A read-only job. The only difference is what the caller does.
weight <- 1
read_weight <- compiler::cmpfun(function(n) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    total
})
observe <- function(poll) {
    job <- background(read_weight, 2000L)
    if (poll) while (!resolved(job)) thread_poll()
    stopifnot(identical(wait(job), 2000))
    unlist(thread_info(job)[c("requests", "session_requests")])
}
print(rbind(wait = observe(FALSE), poll = observe(TRUE)))
