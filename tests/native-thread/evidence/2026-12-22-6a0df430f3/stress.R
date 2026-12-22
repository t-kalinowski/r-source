# Retain only closures and shared bindings while the pool reuses
# its pages. Mix cyclic objects, small slots and separate allocations.
options(warn = 2)
invisible(compiler::enableJIT(0L))
build <- compiler::cmpfun(function(i, key, store) {
    e <- new.env(parent = emptyenv())
    e$self <- e
    e$values <- as.list(rep.int(i, 192L))
    store[[key]] <- list(e, rep.int(i, 512L))
    if (i %% 4L == 0L) invisible(gc())
    e$extra <- rep(i + 1L, 8L)
    function() e$self
})
check <- function(f, i) {
    e <- f()
    stopifnot(identical(e, e$self), identical(e$extra, rep(i + 1L, 8L)),
              identical(e$values, as.list(rep.int(i, 192L))))
}
saved <- list()
for (width in c(1L, 2L, 5L, 8L)) {
    options(threads = width)
    before <- thread_info()
    for (round in 1:8) {
        store <- new.env(parent = emptyenv())
        ids <- seq_len(128L) + 128L * (round - 1L)
        jobs <- lapply(ids, function(i) background(build, i, as.character(i), store))
        invisible(gc(full = FALSE))
        invisible(gc())
        out <- lapply(jobs, wait)
        rm(jobs)
        invisible(gc())
        for (k in seq_along(out)) {
            i <- ids[[k]]
            pair <- store[[as.character(i)]]
            stopifnot(identical(out[[k]](), pair[[1L]]),
                      identical(pair[[2L]], rep.int(i, 512L)))
        }
        rm(store, pair)
        for (k in seq_along(out)) check(out[[k]], ids[[k]])
        saved <- c(saved, list(list(out[[round]], ids[[round]])))
        rm(out)
    }
    invisible(gc())
    for (entry in saved) check(entry[[1L]], entry[[2L]])
    after <- thread_info()
    stopifnot(after$pending == 0L,
              after$worker_collections - before$worker_collections >= 256L)
    cat("PASS at width", width, "with 1024 closures and", length(saved), "retained\n")
}
