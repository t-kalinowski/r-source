# Each process runs one workload at one fixed pool width. Keep all
# futures and results alive through the end of each measurement.
args <- commandArgs(TRUE)
stopifnot(length(args) == 2L)
width <- as.integer(args[1L])
workload <- args[2L]
stopifnot(width %in% 1:5, workload %in% c("scalar", "closure", "cells", "temporary"))
options(threads = width, warn = 2)
one <- compiler::cmpfun(switch(workload,
    scalar = function(i) i + 1L,
    closure = function(i) function() i,
    cells = function(i) as.list(rep.int(i, 32768L)),
    temporary = function(i) {
        total <- 0
        for (k in 1:16384) {
            x <- list(k, i + k)
            total <- total + x[[1]] + x[[2]]
        }
        total
    }
))
n <- switch(workload, scalar = 4096L, closure = 1024L, cells = 10L, temporary = 60L)
inputs <- seq_len(n)
submit <- compiler::cmpfun(function(i) background(one, i))
check <- function(values) {
    switch(workload,
        scalar = identical(values, as.list(inputs + 1L)),
        closure = identical(vapply(values, function(f) f(), 0L), inputs),
        cells = all(vapply(inputs, function(i)
            identical(values[[i]], as.list(rep.int(i, 32768L))), FALSE)),
        temporary = identical(unlist(values), 16384 * (16385 + inputs))
    )
}
rss <- function() {
    line <- grep("^VmRSS:", readLines("/proc/self/status"), value = TRUE)
    as.double(strsplit(line, "[[:space:]]+")[[1L]][2L])
}
run <- compiler::cmpfun(function(sample) {
    invisible(gc())
    before <- thread_info()
    kb <- rss()
    start <- as.numeric(Sys.time())
    jobs <- lapply(inputs, submit)
    values <- lapply(jobs, wait)
    ms <- 1000 * (as.numeric(Sys.time()) - start)
    after <- thread_info()
    used <- rss()
    stopifnot(after$pending == 0L, after$workers == width)
    invisible(gc())
    stopifnot(check(values))
    delta <- function(key) after[[key]] - before[[key]]
    data.frame(workload, width, sample, jobs = n, ms, rss_kib = used, growth_kib = used - kb,
               pages = delta("worker_pages"), local = delta("worker_collections"),
               young = delta("young_collections"), joint = delta("joint_collections"),
               pause_ms = 1000 * delta("gc_pause_seconds"))
})
write.csv(do.call(rbind, lapply(0:5, run)), row.names = FALSE, quote = FALSE)
