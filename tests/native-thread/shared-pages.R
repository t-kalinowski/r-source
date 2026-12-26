options(threads = 1L, warn = 2)
invisible(compiler::enableJIT(0L))

# At width one, a suspended caller and its child share an OS worker.
# The caller's vector stays live, but never belongs to the child's
# allocation area, including when that child collects. Use a separately
# defined closure to avoid publishing the caller's frame.
collect <- function() { gc(); 2 }
parent <- background({
    local <- numeric(1000000L)
    local[[1L]] <- 40
    child <- background(collect)
    answer <- wait(child)
    list(child, local[[1L]] + answer)
})
result <- wait(parent)
stopifnot(identical(result[[2L]], 42),
          thread_info(parent)[["peak_heap_bytes"]] >= 8e6,
          thread_info(result[[1L]])[["peak_heap_bytes"]] < 8e6,
          thread_info(parent)[["worker"]] == thread_info(result[[1L]])[["worker"]])
rm(parent, result)
invisible(gc())

# Partial collections should return dead worker allocations to this
# same allocator. Keep a scalar on one page and drop the rest.
build <- compiler::cmpfun(function(n) {
    chain <- NULL
    for (i in seq_len(n)) chain <- list(i, chain)
    chain[[1L]]
})
initial <- thread_info()$worker_pages
kept <- wait(background(build, 1024L))
warm <- thread_info()$worker_pages
for (i in 1:4) {
    invisible(gc(full = FALSE))
    stopifnot(identical(wait(background(build, 1024L)), 1024L))
}
stopifnot(identical(kept, 1024L),
          thread_info()$worker_pages - warm < warm - initial)
invisible(gc())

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

# Enough short-lived allocations to fill a local generation. Repeating
# the same work should reuse it instead of acquiring a new generation
# of pages on every call.
temporary <- compiler::cmpfun(function(n) {
    sum <- 0
    for (i in seq_len(n)) {
        x <- list(i, i + 1L)
        sum <- sum + x[[1L]] + x[[2L]]
    }
    sum
})
run <- function() wait(background(temporary, 32768L))
initial <- thread_info()
expected <- 32768 * 32770
stopifnot(run() == expected)
warm <- thread_info()
for (i in 1:4) stopifnot(run() == expected)
again <- thread_info()
stopifnot(again$worker_collections - warm$worker_collections >= 4,
          again$worker_pages - warm$worker_pages < warm$worker_pages - initial$worker_pages)

# The same amount of vector storage can be reused across calls and
# element types. A result still in the caller must stay untouched.
held <- wait(background(rep.int, 2.5, 20000L))
last <- compiler::cmpfun(function(value, n) {
    x <- rep.int(value, n)
    out <- x[[n]]
    x <- NULL
    invisible(gc())
    out
})
stopifnot(identical(wait(background(last, 1.25, 20000L)), 1.25),
          identical(wait(background(last, 3L, 20000L)), 3L))
before <- thread_info()
stopifnot(identical(wait(background(last, 7L, 40000L)), 7L),
          identical(wait(background(last, 2.5, 10000L)), 2.5))
after <- thread_info()
stopifnot(isTRUE(after$worker_vector_reuses - before$worker_vector_reuses >= 2))
second <- wait(background(rep.int, 1.5, 20000L))
invisible(gc())
stopifnot(identical(held, rep.int(2.5, 20000L)),
          identical(second, rep.int(1.5, 20000L)))

cat("Worker allocation reuses slots alongside live results\n")

# A batch can add more live nodes than remain before the next GC
# trigger. Retain enough distinct results to cross that boundary.
options(threads = 2L)
make <- function(i) list(i, list(-i, i + 1L))
held <- vector("list", 100L)
invisible(gc())
for (i in seq_along(held)) held[[i]] <- mtlapply(1:2000, make)
report <- gc()
stopifnot(all(vapply(held, identical, FALSE, lapply(1:2000, make))),
          report["Ncells", "gc trigger"] >= report["Ncells", "used"])
cat("Retained results can cross the session collection threshold\n")
