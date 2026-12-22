# A list with repeated references has one vector to adopt regardless of
# length. Raise its length without increasing the number of new objects.
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L)
n <- as.integer(args[1L])
options(threads = 1L, warn = 2L)
dyn.load("region.so")
value <- rep(7, 32L)
build <- compiler::cmpfun(function(x, n) rep.int(list(x), n))
get_result <- compiler::cmpfun(function(x, n) wait(background(build, x, n)))
expected <- build(value, n)
stopifnot(identical(get_result(value, n), expected))
invisible(gc())
invisible(.C("measure_start"))
got <- get_result(value, n)
invisible(.C("measure_end"))
stopifnot(identical(got, expected))
got[[1L]][[1L]] <- 11
stopifnot(identical(value[[1L]], 7), identical(got[[2L]], value),
          identical(got[[n]], value), identical(got[[1L]][[1L]], 11))
