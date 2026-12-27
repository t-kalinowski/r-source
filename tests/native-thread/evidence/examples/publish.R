# Run with the fork's Rscript --vanilla in a fresh session.
# This comparison applies when nobody needs to see intermediate writes.
args <- commandArgs(TRUE)
stopifnot(length(args) <= 1L, exists("mtlapply"))
minutes <- faithful$waiting
sample_mean <- function(i) {
    set.seed(i)
    mean(sample(minutes, replace = TRUE))
}

update_each <- function(input, cache) {
    # Resolve the cache before starting the map so only writes need the session.
    force(cache)
    mtlapply(input, function(i) {
        value <- sample_mean(i)
        key <- paste0("draw-", i)
        cache[[key]] <- value
        options(boot.last = key)
        value
    })
}

update_after <- function(input, cache) {
    means <- mtlapply(input, sample_mean)
    keys <- paste0("draw-", input)
    list2env(setNames(means, keys), envir = cache)
    options(boot.last = keys[length(keys)])
    means
}

compare <- function(width) {
    old <- options(threads = width, boot.last = NULL)
    on.exit(options(old))
    input <- 1:200
    keys <- paste0("draw-", input)
    expected <- lapply(input, sample_mean)
    cache <- structure(new.env(parent = emptyenv()), class = "boot_cache")
    empty <- setNames(as.list(rep(NA_real_, length(input))), keys)
    methods <- list(each = update_each, after = update_after)
    # Warm the pool, functions, names and cache. Time repeated updates.
    for (run in methods) stopifnot(identical(run(input, cache), expected))
    rows <- list()
    for (i in 1:15) {
        order <- if (i %% 2L) names(methods) else rev(names(methods))
        for (when in order) {
            run <- methods[[when]]
            list2env(empty, envir = cache)
            options(boot.last = NULL)
            invisible(gc())
            before <- thread_info()$session_requests
            start <- as.numeric(Sys.time())
            values <- run(input, cache)
            ms <- 1000 * (as.numeric(Sys.time()) - start)
            requests <- thread_info()$session_requests - before
            stopifnot(identical(values, expected),
                      identical(unname(mget(keys, cache)), expected),
                      getOption("boot.last") %in% keys)
            if (when == "after")
                stopifnot(identical(getOption("boot.last"), keys[length(keys)]))
            rows[[length(rows) + 1L]] <- data.frame(width, i, when, ms, requests)
        }
    }
    do.call(rbind, rows)
}

out <- do.call(rbind, lapply(1:5, compare))
if (length(args)) write.csv(out, args[1L], row.names = FALSE)
times <- aggregate(cbind(requests, ms) ~ width + when, out, median)
times$when <- factor(times$when, c("each", "after"), c("Each draw", "After the map"))
cat("Median requests to the session and elapsed ms for 200 means\n")
print(times[order(times$width, times$when), ], row.names = FALSE, digits = 4)
