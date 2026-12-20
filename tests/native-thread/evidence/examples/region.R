args <- commandArgs(TRUE)
stopifnot(length(args) == 2L)
options(threads = as.integer(args[2L]), warn = 2L)
dyn.load("region.so")
weight <- 2.5
minutes <- faithful$waiting
n <- 32768L
work <- switch(args[[1L]],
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
    boot = list(1:200, function(i) {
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
    }))
x <- work[[1L]]
fn <- compiler::cmpfun(work[[2L]])
expected <- lapply(x, fn)
stopifnot(identical(mtlapply(x, fn), expected))
invisible(gc())
invisible(.C("measure_start"))
value <- mtlapply(x, fn)
invisible(.C("measure_end"))
stopifnot(identical(value, expected))
