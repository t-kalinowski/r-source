args <- commandArgs(TRUE)
width <- as.integer(args[[1L]])
kind <- args[[2L]]
stopifnot(width %in% c(2L, 5L), kind %in% c("event", "future"))
options(warn = 2L, threads = width)
invisible(compiler::enableJIT(0L))
set.seed(47L)
if (kind == "future") invisible(runif(6L))
expected <- .Random.seed
set.seed(47L)
stopifnot(thread_info()$workers == 0L)
if (kind == "event") {
    start <- Sys.time()
    fd <- thread_event_fd()
    finish <- Sys.time()
    stopifnot(fd >= 0, identical(fd, thread_event_fd()))
} else {
    start <- Sys.time()
    value <- wait(background(identity, 42L))
    finish <- Sys.time()
    stopifnot(identical(value, 42L))
}
info <- thread_info()
stopifnot(identical(expected, .Random.seed), info$workers == width, info$pending == 0L)
cat(1e6 * (as.numeric(finish) - as.numeric(start)), "\n")
