# Use one diagnostic build. Only change whether publishing a completed
# job closes and reopens the lookup tables before adopting its result.
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L)
width <- as.integer(args)
stopifnot(width %in% 1:5)
options(threads = width, warn = 2L)
for (expr in parse("doc/native-threads-site/compare.R", keep.source = FALSE))
    if (is.call(expr) && identical(expr[[1L]], quote(`<-`)) &&
        is.symbol(expr[[2L]]) && as.character(expr[[2L]]) %in% c("f", "futures"))
        eval(expr, .GlobalEnv)
expected <- lapply(1:60, f)
closed <- nzchar(Sys.getenv("R_STUDY_CLOSE_ON_PUBLISH"))
measure <- function(i) {
    invisible(gc())
    before <- thread_info()
    start <- as.numeric(Sys.time())
    values <- futures(1:60, f)
    ms <- 1e3 * (as.numeric(Sys.time()) - start)
    after <- thread_info()
    stopifnot(identical(expected, values), after$pending == 0L, after$workers == width)
    delta <- function(k) after[[k]] - before[[k]]
    data.frame(sample = i, elapsed_ms = ms, updates = delta("table_updates"),
               joint = delta("joint_collections"), young = delta("young_collections"),
               session_requests = delta("session_requests"))
}
invisible(measure(0L))
results <- do.call(rbind, lapply(1:5, measure))
stopifnot(all(results$updates >= 60L * closed))
write.csv(results, row.names = FALSE, quote = FALSE)
