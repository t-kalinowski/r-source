# Count instructions in warmed interpreter paths. No pending worker jobs.
options(warn = 2L)
invisible(compiler::enableJIT(0L))
dll <- dyn.load("measure.so")
begin <- getNativeSymbolInfo("record_start", dll)
finish <- getNativeSymbolInfo("record_end", dll)
work <- lapply(list(
    increments = function() {
        f <- function(i) i + 1L
        for (i in seq_len(100L)) result <- lapply(1:200, f)
        result
    },
    closures = function() {
        f <- function(x) { x <- as.double(x); x * x + 1 }
        sum(vapply(seq_len(20000L), f, numeric(1)))
    },
    allocations = function() {
        sum(vapply(seq_len(10000L), function(i) sum(rep.int(as.double(i), 64L)), numeric(1)))
    },
    arithmetic = function() {
        s <- 0
        for (i in seq_len(100000L)) s <- s + 1.25
        s
    },
    temporary = function() {
        x <- NULL
        for (i in seq_len(40000L)) x <- list(i, x)
        x[[1L]]
    },
    subsets = function() {
        f <- function(i) c(i, -i)
        x <- seq_len(10000L) + 0L
        sum(unlist(lapply(x, f)))
    }
), compiler::cmpfun)
measure <- function(name) {
    f <- work[[name]]
    answer <- f()
    stopifnot(identical(f(), answer))
    invisible(gc())
    invisible(gc())
    invisible(.C(begin))
    value <- f()
    invisible(.C(finish, name))
    stopifnot(identical(value, answer))
    cat(name, unlist(value)[[1L]], "\n")
}
invisible(lapply(names(work), measure))
