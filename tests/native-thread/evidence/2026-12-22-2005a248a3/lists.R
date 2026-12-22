# Return five lists with 524,288 slots apiece. This keeps the job count
# and output size constant while changing the number of workers.
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L)
width <- as.integer(args)
stopifnot(width %in% c(1L, 5L))
options(threads = width, warn = 2)
x <- rep(7, 32L)
build <- compiler::cmpfun(function(x) rep.int(list(x), 524288L))
expected <- rep(list(build(x)), 5L)
submit <- compiler::cmpfun(function(i) background(build, x))
run <- compiler::cmpfun(function() lapply(lapply(1:5, submit), wait))
stopifnot(identical(run(), expected), thread_info()$workers == width)
for (i in 1:5) {
    invisible(gc())
    start <- as.numeric(Sys.time())
    result <- run()
    elapsed <- 1000 * (as.numeric(Sys.time()) - start)
    stopifnot(identical(result, expected), thread_info()$pending == 0L)
    cat(i, round(elapsed, 6), sep = ",")
    cat("\n")
    rm(result)
}
