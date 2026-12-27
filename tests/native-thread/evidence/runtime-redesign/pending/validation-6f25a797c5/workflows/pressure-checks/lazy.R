options(threads = 2L, warn = 2L)
cell <- 1048576 / 8
gate <- new.env(parent = emptyenv())
limit <- ceiling(gc()["Vcells", "gc trigger"] / cell)
stopifnot(mem.maxVSize(limit) == limit)
n <- as.integer((limit + 8) * cell)
f <- function(i, load) {
    if (i == 1L) {
        gate$started <- TRUE
        while (is.null(gate$go)) {}
        numeric(n)
    } else load
}
# The caller is still forcing a supplied argument when the other
# input finishes. It must finish the argument before reporting the error.
caught <- tryCatch(mtlapply(1:2, f, load = {
    while (is.null(gate$started)) thread_poll()
    gate$go <- TRUE
    while (thread_info()$live_tasks >= 2L) thread_poll()
    gate$done <- TRUE
    42L
}), error = identity)
stopifnot(isTRUE(gate$done), inherits(caught, "error"),
          grepl("mem.maxVSize()", conditionMessage(caught), fixed = TRUE),
          identical(mtlapply(1:2, identity), list(1L, 2L)),
          gc()["Vcells", "gc trigger"] <= limit * cell)
cat("PASS lazy\n")
