# The same environment and number of reads in each case.
options(warn = 2)
invisible(compiler::enableJIT(0L))
e <- new.env(parent = emptyenv())
e$x <- 1
dollar <- function(e) {
    s <- 0
    for (i in seq_len(5000000L)) s <- s + e$x
    s
}
bracket <- function(e) {
    s <- 0
    for (i in seq_len(5000000L)) s <- s + e[["x"]]
    s
}
cases <- list(compiled_dollar = compiler::cmpfun(dollar),
              compiled_bracket = compiler::cmpfun(bracket),
              interpreted_dollar = dollar)
measure <- function(name) {
    fn <- cases[[name]]
    stopifnot(identical(fn(e), 5000000))
    elapsed <- vapply(seq_len(7L), function(i) {
        time <- system.time(value <- fn(e))
        stopifnot(identical(value, 5000000))
        time[["elapsed"]]
    }, 0)
    data.frame(workload = name, iteration = seq_along(elapsed), elapsed)
}
write.csv(do.call(rbind, lapply(names(cases), measure)), stdout(), row.names = FALSE)
