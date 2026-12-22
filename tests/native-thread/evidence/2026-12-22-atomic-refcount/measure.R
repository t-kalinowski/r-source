# Run one width per process. Load the original functions without executing
# the timing loops at the end of their respective scripts.
args <- commandArgs(TRUE)
stopifnot(length(args) == 5L)
root <- args[1L]
lane <- args[2L]
runs <- as.integer(args[3L])
out <- args[4L]
home <- normalizePath(args[5L])
stopifnot(lane %in% c("stock", "serial", "caller", as.character(1:5)), runs > 0L,
          identical(normalizePath(R.home()), home),
          any(endsWith(readLines("/proc/self/maps"), file.path(home, "lib/libR.so"))))
stock <- lane == "stock"
if (stock) {
    stopifnot(!exists("thread_info", baseenv(), inherits = FALSE))
    lane <- "serial"
}
load_cases <- function(script, ids) {
    expr <- parse(file.path(root, script), keep.source = FALSE)
    for (e in expr) {
        if (is.call(e) && identical(e[[1L]], quote(`<-`)) &&
            is.symbol(e[[2L]]) && as.character(e[[2L]]) %in% ids)
            eval(e, .GlobalEnv)
    }
    stopifnot(all(ids %in% ls(.GlobalEnv)))
}
load_cases("doc/native-threads-site/compare.R",
           c("f", "futures", "minutes", "resample", "add", "weight", "add_free", "increment"))
load_cases("tests/native-thread/shared-benchmark.R", "allocate")

# A width-one map runs in the session. Separately run a complete lapply
# in a single worker using a single future, including dispatch and wait.
one_worker <- function(x, fun, ...) wait(background(lapply, x, fun, ...))
width <- switch(lane, serial = 0L, caller = 1L, as.integer(lane))
options(threads = max(width, 1L), warn = 2L)
map <- switch(lane, serial = lapply, "1" = one_worker, mtlapply)
sizes <- rep(52428L, 60L)
diagnostic <- nzchar(Sys.getenv("STUDY_COUNTS"))
if (diagnostic) {
    lib <- dyn.load(Sys.getenv("STUDY_COUNTS"))
    begin <- getNativeSymbolInfo("refcount_start", lib)$address
    end <- getNativeSymbolInfo("refcount_end", lib)$address
}
answers <- file(paste0(out, ".answers"), "wb")

measure <- function(name, apply, x, fun, ..., repeats = 1L) {
    expected <- lapply(x, fun, ...)
    if (name != "pi_futures") serialize(expected, answers, version = 2)
    times <- numeric(runs)
    if (diagnostic) counters <- matrix(0, runs, 8L)
    for (i in 0:runs) {
        invisible(gc())
        if (diagnostic) .Call(begin) else start <- as.numeric(Sys.time())
        for (j in seq_len(repeats)) result <- apply(x, fun, ...)
        if (diagnostic) tally <- .Call(end) else ms <- (as.numeric(Sys.time()) - start) * 1000
        stopifnot(identical(result, expected))
        if (i && diagnostic) counters[i, ] <- tally
        if (i && !diagnostic) times[i] <- ms
    }
    if (diagnostic) {
        colnames(counters) <- paste(rep(c("main","worker"), each = 4L),
                                    c("plain", "inc", "dec", "retry"), sep = "_")
        data.frame(name, sample = seq_len(runs), counters)
    } else data.frame(name, sample = seq_len(runs), ms = round(times, 6))
}

results <- rbind(
    measure("pi_map", map, 1:60, f),
    if (!lane %in% c("serial", "caller")) measure("pi_futures", futures, 1:60, f),
    measure("bootstrap", map, 1:200, resample),
    measure("loops", map, sizes, add, weight),
    measure("lexical", map, sizes, add_free),
    measure("uneven", map, c(sizes, rep(100L, 1140L)), add, weight),
    measure("tiny", map, 1:200, increment, repeats = 40L),
    measure("allocate", map, rep(16384L, 60L), allocate)
)
close(answers)
if (!stock) {
    status <- thread_info()
    stopifnot(status$pending == 0L,
              status$workers == if (lane %in% c("serial", "caller")) 0L else width)
}
write.csv(results, out, row.names = FALSE)
