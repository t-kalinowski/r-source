args <- commandArgs(TRUE)
stopifnot(length(args) == 2L, args[1L] %in% c("map", "wait"))
n <- as.integer(args[2L])
stopifnot(n > 0L)
options(warn = 2L)
invisible(compiler::enableJIT(0L))
set.seed(741L)

if (args[1L] == "map") {
    options(threads = 2L)
    for (i in seq_len(n))
        stopifnot(identical(mtlapply(1:2, identity), list(1L, 2L)))
} else {
    # No child can start until its parent gives up the sole worker.
    options(threads = 1L)
    parent <- function(n) {
        values <- integer(n)
        for (i in seq_len(n)) values[i] <- wait(background(identity, i))
        values
    }
    stopifnot(identical(wait(background(parent, n)), seq_len(n)))
}
