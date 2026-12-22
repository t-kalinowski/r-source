# Keep 60 calls and change only the number of additions in each.
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L, Sys.getenv("R_REFCOUNT_STUDY") == "on")
setwd(args[[1L]])
options(threads = 5L, warn = 2L)
lib <- dyn.load(normalizePath("read-counts.so"))
begin <- getNativeSymbolInfo("refcount_start", lib)$address
end <- getNativeSymbolInfo("refcount_end", lib)$address
for (e in parse("original-src/doc/native-threads-site/compare.R", keep.source = FALSE)) {
    if (is.call(e) && identical(e[[1L]], quote(`<-`)) &&
        is.symbol(e[[2L]]) && as.character(e[[2L]]) %in% c("add", "add_free", "weight"))
        eval(e, .GlobalEnv)
}
loop <- function(map, n, lexical) {
    values <- rep(n, 60L)
    invisible(gc())
    .Call(begin)
    answer <- if (lexical) map(values, add_free) else map(values, add, weight)
    counts <- .Call(end)
    stopifnot(identical(answer, rep(list(n * weight), 60L)))
    counts
}
result <- list()
for (mode in c("lapply", "mtlapply")) {
    for (lexical in c(FALSE, TRUE)) {
        for (n in c(64L, 52428L)) {
            work <- match.fun(mode)
            invisible(loop(work, n, lexical))
            for (sample in 1:3) {
                z <- loop(work, n, lexical)
                result[[length(result) + 1L]] <- data.frame(
                    mode, lexical, n, sample, main = z[2L] + z[3L] - z[4L],
                    worker = z[6L] + z[7L] - z[8L])
            }
        }
    }
}
write.csv(do.call(rbind, result), "loop-counts.csv", row.names = FALSE, quote = FALSE)

# Count the original serial workloads in the same diagnostic build.
for (e in parse("original-src/tests/native-thread/baseline.R", keep.source = FALSE)) {
    if (is.call(e) && identical(e[[1L]], quote(`<-`)) && identical(e[[2L]], quote(cases)))
        eval(e, .GlobalEnv)
}
count <- function(work) {
    invisible(gc())
    .Call(begin)
    ans <- work()
    updates <- .Call(end)
    list(ans, updates)
}
out <- list()
for (name in names(cases)) {
    work <- cases[[name]]
    expected <- work()
    stopifnot(identical(count(work)[[1L]], expected))
    for (sample in 1:3) {
        data <- count(work)
        stopifnot(identical(data[[1L]], expected))
        z <- data[[2L]]
        out[[length(out) + 1L]] <- data.frame(name, sample, inc = z[2L], dec = z[3L], retry = z[4L])
    }
}
write.csv(do.call(rbind, out), "baseline-counts.csv", row.names = FALSE, quote = FALSE)
