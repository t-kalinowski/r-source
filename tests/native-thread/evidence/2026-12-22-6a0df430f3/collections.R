# Ten consecutive batches of futures. Let R decide when to collect, even
# between batches. Run each combination of workload and width in a fresh R.
args <- commandArgs(TRUE)
stopifnot(length(args) == 2L)
width <- as.integer(args[1L])
workload <- args[2L]
stopifnot(width %in% 1:5, workload %in% c("pi", "bootstrap", "allocate", "both", "return"))
options(threads = width, warn = 2L)

# Reuse the functions from the timing study, without its calls to gc().
load_case <- function(path, names) {
    for (expr in parse(path, keep.source = FALSE)) {
        if (is.call(expr) && identical(expr[[1L]], quote(`<-`)) &&
            is.symbol(expr[[2L]]) && as.character(expr[[2L]]) %in% names)
            eval(expr, .GlobalEnv)
    }
    stopifnot(all(names %in% ls(.GlobalEnv)))
}
load_case("doc/native-threads-site/compare.R", c("f", "minutes", "resample"))
load_case("tests/native-thread/shared-benchmark.R", "allocate")
payload <- function(i) rep.int(i, 262144L)  # 1 MiB of integers
fun <- switch(workload, pi = f, bootstrap = resample, allocate = , both = allocate,
              return = payload)
inputs <- switch(workload, bootstrap = 1:200, allocate = , both = rep(16384L, 60L), 1:60)
expected <- lapply(inputs, fun)

# In the "both" case give the caller its own allocation work. No shared
# mutation, native callbacks or explicit collection is needed.
batch <- function(i) {
    before <- thread_info()
    start <- as.numeric(Sys.time())
    jobs <- lapply(inputs, function(n) background(fun, n))
    if (workload == "both")
        for (k in 1:60) tmp <- payload(k)
    values <- lapply(jobs, wait)
    elapsed <- as.numeric(Sys.time()) - start
    after <- thread_info()
    stopifnot(identical(values, expected), after$pending == 0L, after$workers == width)
    if (workload == "both") stopifnot(identical(tmp, payload(60L)))
    info <- do.call(rbind, lapply(jobs, thread_info))
    delta <- function(key) after[[key]] - before[[key]]
    stopifnot(delta("worker_collections") == sum(info[, "collections"]))
    data.frame(workload, width, batch = i, jobs = length(jobs),
               pages = delta("worker_pages"), private = delta("worker_collections"),
               young = delta("young_collections"), joint = delta("joint_collections"),
               elapsed_ms = 1e3 * elapsed, private_ms = 1e3 * sum(info[, "collection_seconds"]),
               park_ms = 1e3 * delta("park_seconds"), joint_ms = 1e3 * delta("gc_pause_seconds"),
               native_ms = 1e3 * delta("native_pause_seconds"), promoted = sum(info[, "promoted"]))
}
invisible(batch(0L))
write.csv(do.call(rbind, lapply(1:10, batch)), row.names = FALSE, quote = FALSE)
