args <- commandArgs(TRUE)
stopifnot(length(args) == 2L)
one_worker <- args[2L] == "worker"
options(threads = if (one_worker) 2L else as.integer(args[2L]), warn = 2L)
dyn.load("region.so")
weight <- 2.5
minutes <- faithful$waiting
n <- 32768L
if (args[1L] == "nested")
    step <- compiler::cmpfun(function(weight, unused) weight + 1)
if (args[1L] == "many") {
    code <- serialize(compiler::cmpfun(function(i) i + 1L), NULL)
    funs <- lapply(1:512, function(i) unserialize(code))
}
work <- switch(args[[1L]],
    nested = list(rep(500L, 12L), function(n) {
        total <- 0
        for (i in seq_len(n))
            total <- step(unused = stop("never"), weight = total)
        total
    }),
    many = list(rep(1:512, 4L), function(i) funs[[i]](i)),
    local = list(rep(n, 4L), function(n) {
        x <- 2.5
        value <- 0
        for (i in seq_len(n)) value <- value + x
        value
    }),
    free = list(rep(n, 4L), function(n) {
        value <- 0
        for (i in seq_len(n)) value <- value + weight
        value
    }),
    boot = , long = list(seq_len(if (args[1L] == "boot") 200L else 2000L), function(i) {
        set.seed(i)
        draw <- sample(minutes, replace = TRUE)
        mean(draw)
    }),
    tiny = list(1:200, function(i) i + 1L),
    pi = list(1:12, function(i) {
        set.seed(i)
        x <- runif(4096L)
        y <- runif(4096L)
        4 * mean(x*x + y*y <= 1)
    }),
    stop("unknown workload"))
x <- work[[1L]]
fn <- compiler::cmpfun(work[[2L]])
expected <- lapply(x, fn)
if (one_worker) {
    # Width one runs in the session. Give a single worker the whole
    # lapply call, including its inputs, as one item in a wider map.
    x <- list(list(x, fn))
    fn <- compiler::cmpfun(function(item) lapply(item[[1L]], item[[2L]]))
    expected <- list(expected)
}
stopifnot(identical(mtlapply(x, fn), expected))
invisible(gc())
invisible(.C("measure_start"))
value <- mtlapply(x, fn)
invisible(.C("measure_end"))
stopifnot(identical(value, expected))
