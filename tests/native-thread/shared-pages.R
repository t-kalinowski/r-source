options(threads = 1L, warn = 2)
invisible(compiler::enableJIT(0L))

# Keep every result live. A scalar should take one slot, leaving room
# on the same page for the next invocation on this worker.
increment <- compiler::cmpfun(function(i) i + 1L)
stopifnot(wait(background(increment, 0L)) == 1L)
before <- thread_info()
jobs <- lapply(1:256, function(i) background(increment, i))
values <- lapply(jobs, wait)
after <- thread_info()
stopifnot(identical(values, as.list(2:257)),
          isTRUE(after$worker_pages - before$worker_pages < length(jobs)))

# Mix small and large objects, cycles, and closures. Collect locally
# between allocations, then globally with only the returned values live.
build <- function(i) {
    e <- new.env(parent = emptyenv())
    e$self <- e
    e$x <- list(i + 1L, rep(i, 40L))
    invisible(gc())
    function() e$self$x
}
closures <- lapply(1:64, function(i) wait(background(build, i)))
stopifnot(isTRUE(thread_info()$worker_collections - after$worker_collections >= 64))
rm(jobs)
invisible(gc())
for (i in 1:64) {
    stopifnot(identical(closures[[i]](), list(i + 1L, rep(i, 40L))))
}
stopifnot(identical(values, as.list(2:257)))

# A full collection should give unused slots back to this worker even
# if the page still holds a result. The worker is idle during each GC.
before <- thread_info()
retained <- lapply(1:12, function(i) {
    x <- wait(background(increment, i))
    invisible(gc())
    x
})
stopifnot(identical(retained, as.list(2:13)),
          thread_info()$worker_pages - before$worker_pages < length(retained))
cat("Worker allocation reuses slots alongside live results\n")
