args <- commandArgs(TRUE)
stopifnot(length(args) == 2L)
w <- as.integer(args[[1L]])
options(threads = w, warn = 2)
invisible(compiler::enableJIT(0L))
temp <- compiler::cmpfun(function(n) {
    total <- 0
    for (i in seq_len(n)) {
        x <- list(i, i + 1L)
        total <- total + x[[1L]] + x[[2L]]
    }
    total
})
chain <- compiler::cmpfun(function(n) {
    x <- NULL
    for (i in seq_len(n)) x <- list(i, x)
    x[[1L]] + 1L
})
distinct <- compiler::cmpfun(function(n) {
    lapply(seq_len(n), function(i) list(i, i + 1L))
})
atomic <- compiler::cmpfun(function(n) rep.int(1.5, n))
invisible(mtlapply(seq_len(w), identity))
measure <- function(fn, n, repetitions, tag) {
    input <- rep.int(n, w)
    expected <- fn(n)
    invisible(gc())
    before <- thread_info()
    t0 <- proc.time()
    start <- as.numeric(Sys.time())
    for (i in seq_len(repetitions)) v <- mtlapply(input, fn)
    dt <- 1000 * (as.numeric(Sys.time()) - start)
    cpu <- 1000 * sum((proc.time()-t0)[1:2])
    after <- thread_info()
    stopifnot(all(vapply(v, identical, FALSE, expected)))
    v <- NULL
    t1 <- as.numeric(Sys.time())
    invisible(gc())
    reclaim <- 1000 * (as.numeric(Sys.time())-t1)
    delta <- function(name) after[[name]] - before[[name]]
    cat(w, tag, round(dt,3), cpu, round(reclaim,3),
        delta("worker_collections"), delta("joint_collections"),
        round(1000 * delta("gc_pause_seconds"),3),
        delta("worker_pages"),"\n")
}
for (i in seq_len(as.integer(args[[2L]]))) {
    measure(temp, 65536L, 5L, "temp")
    measure(chain, 65536L, 3L, "chain")
    measure(distinct, 8192L, 2L, "distinct")
    measure(atomic, 1000000L, 5L, "atomic")
}
