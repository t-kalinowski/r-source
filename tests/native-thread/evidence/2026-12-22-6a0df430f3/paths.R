# This diagnostic build also uses a map worker at width one.
args <- commandArgs(TRUE)
stopifnot(length(args) == 2L)
mode <- args[[1L]]
width <- as.integer(args[[2L]])
stopifnot(mode %in% c("clock", "untimed", "direct", "map"),
          width %in% 1:5, mode == "map" || width == 1L)
options(threads = width, warn = 2L)
Sys.setenv(R_STUDY_READS = switch(mode, clock = "0", untimed = "1", direct = "2", map = "0"))

load_case <- function(path, names) {
    for (expr in parse(path, keep.source = FALSE)) {
        if (is.call(expr) && identical(expr[[1L]], quote(`<-`)) &&
            is.symbol(expr[[2L]]) && as.character(expr[[2L]]) %in% names)
            eval(expr, .GlobalEnv)
    }
    stopifnot(all(names %in% ls(.GlobalEnv)))
}
load_case("doc/native-threads-site/compare.R",
          c("f", "minutes", "resample", "add", "weight", "add_free", "increment"))
load_case("tests/native-thread/shared-benchmark.R", "allocate")
measure <- function(name, x, fun, ..., repeats = 1L) {
    expected <- lapply(x, fun, ...)
    timed <- function(i) {
        invisible(gc())
        before <- thread_info()
        start <- as.numeric(Sys.time())
        if (mode == "map") {
            for (j in seq_len(repeats)) values <- mtlapply(x, fun, ...)
        } else {
            for (j in seq_len(repeats)) {
                job <- background(lapply, x, fun, ...)
                values <- wait(job)
            }
        }
        ms <- 1000 * (as.numeric(Sys.time()) - start)
        after <- thread_info()
        stopifnot(identical(values, expected), after$pending == 0L, after$workers == width)
        if (mode != "map" && name == "lexical")
            stopifnot((thread_info(job)[["request_seconds"]] > 0) == (mode == "clock"))
        delta <- function(k) after[[k]] - before[[k]]
        data.frame(mode, width, name, sample = i, ms,
                   requests = delta("requests"), session = delta("session_requests"),
                   local = delta("worker_collections"), joint = delta("joint_collections"))
    }
    invisible(timed(0L))
    do.call(rbind, lapply(1:5, timed))
}
sizes <- rep(52428L, 60L)
result <- rbind(
    measure("pi_map", 1:60, f),
    measure("bootstrap", 1:200, resample),
    measure("loops", sizes, add, weight),
    measure("lexical", sizes, add_free),
    measure("uneven", c(sizes, rep(100L, 1140L)), add, weight),
    measure("tiny", 1:200, increment, repeats = 40L),
    measure("allocate", rep(16384L, 60L), allocate)
)
write.csv(result, row.names = FALSE, quote = FALSE)
