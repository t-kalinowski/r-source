# Isolate the effect of earlier jobs on a five-worker vector map.
args <- commandArgs(TRUE)
stopifnot(length(args) == 2L, args[1L] %in% c("first", "after"))
n <- as.integer(args[2L])
options(threads = 5L, warn = 2)
probe <- new.env()
for (expr in parse("tests/native-thread/evidence/2026-12-22-atomic-refcount/split.R",
                   keep.source = FALSE)) {
    if (is.call(expr) && identical(expr[[1L]], quote(`<-`)) &&
        is.symbol(expr[[2L]]) && as.character(expr[[2L]]) %in% c("cases", "sizes", "measure"))
        eval(expr, probe)
}
probe$run <- mtlapply
fun <- compiler::cmpfun(probe$cases$vector_arithmetic)
if (args[1L] == "after")
    for (id in c("arithmetic_loop", "closures", "allocations"))
        invisible(probe$measure(id))

# Linux /proc/self/stat field 10 (minflt) counts minor faults in all threads.
faults <- function() {
    fields <- strsplit(readLines("/proc/self/stat"), " ", fixed = TRUE)[[1L]]
    as.numeric(fields[10L])
}
inputs <- rep.int(n, 60L)
answer <- rep.int(list(fun(n)), 60L)
sample_one <- function(i) {
    invisible(gc())
    before <- thread_info()
    start_faults <- faults()
    cpu <- proc.time()
    start <- as.numeric(Sys.time())
    values <- mtlapply(inputs, fun)
    ms <- 1000 * (as.numeric(Sys.time()) - start)
    cpu <- proc.time() - cpu
    minor <- faults() - start_faults
    after <- thread_info()
    stopifnot(identical(values, answer), after$pending == 0L, after$workers == 5L,
              after$promoted_jobs == 0L)
    reuses <- if (!is.null(after$worker_vector_reuses))
        after$worker_vector_reuses - before$worker_vector_reuses else NA_real_
    rss <- grep("^VmRSS:", readLines("/proc/self/status"), value = TRUE)
    data.frame(history = args[1L], n, sample = i, ms = round(ms, 6),
               user_ms = 1000 * cpu[[1L]], system_ms = 1000 * cpu[[2L]],
               minflt = minor, reuses, rss_kib = as.numeric(strsplit(rss, "[[:space:]]+")[[1L]][2L]))
}
write.csv(do.call(rbind, lapply(0:5, sample_one)), row.names = FALSE, quote = FALSE)
