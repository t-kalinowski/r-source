# Time compiled addition before starting any workers.
lib <- Sys.getenv("CHECK_LIBR")
stopifnot(any(grepl(lib, readLines("/proc/self/maps", warn = FALSE), fixed = TRUE)))
add <- compiler::cmpfun(function(n, delta) {
    total <- 0
    for (i in seq_len(n)) total <- total + delta
    total
})
sizes <- rep(131072L, 24L)
expected <- as.list(sizes * 2.5)
stopifnot(identical(lapply(sizes, add, 2.5), expected))
for (i in 1:5) {
    invisible(gc())
    start <- as.numeric(Sys.time())
    x <- lapply(sizes, add, 2.5)
    ms <- 1000 * (as.numeric(Sys.time()) - start)
    stopifnot(identical(x, expected))
    cat(Sys.getenv("GAP"), Sys.getenv("ROUND"), i, ms, sep = ",")
    cat("\n")
}
