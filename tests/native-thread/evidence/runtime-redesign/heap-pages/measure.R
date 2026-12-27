# One fresh Linux process per observation. See README.md for the paired run.
args <- commandArgs(TRUE)
stopifnot(length(args) == 4L)
build <- args[[1L]]
trial <- as.integer(args[[2L]])
workload <- args[[3L]]
n <- as.integer(args[[4L]])
stopifnot(trial >= 1L, workload %in% c("pairs", "integers", "temporary"), n > 1L)
options(threads = 2L, warn = 2L)
invisible(compiler::enableJIT(0L))

memory <- function() {
    status <- readLines("/proc/self/status")
    kib <- function(key) {
        field <- status[startsWith(status, paste0(key, ":"))]
        as.double(strsplit(field, "[[:space:]]+")[[1L]][2L])
    }
    c(rss = kib("VmRSS"), peak = kib("VmHWM"))
}

work <- switch(workload,
    pairs = function(n) vector("pairlist", n),
    integers = function(n) as.list(seq_len(n)),
    temporary = function(n) {
        result <- NULL
        for (i in seq_len(n)) result <- list(i, result)
        result[[1L]]
    })
work <- compiler::cmpfun(work)
invisible(mtlapply(rep.int(32L, 2L), work))
set.seed(47L)
invisible(runif(6L))
target <- .Random.seed
set.seed(47L)
invisible(gc(reset = TRUE))
before <- thread_info()
start <- memory()
cpu <- proc.time()
t0 <- Sys.time()
answer <- mtlapply(rep.int(n, 2L), work)
t1 <- Sys.time()
cpu <- proc.time() - cpu
finish <- memory()
after <- thread_info()
stopifnot(length(answer) == 2L, identical(.Random.seed, target))

# Check values after tracing the returned objects. Avoid constructing a
# second full copy of either large list in the measuring process.
invisible(gc())
for (x in answer) {
    if (workload == "pairs")
        stopifnot(is.pairlist(x), length(x) == n, is.null(x[[1L]]), is.null(x[[n]]))
    if (workload == "integers")
        stopifnot(is.list(x), length(x) == n, identical(x[[1L]], 1L), identical(x[[n]], n))
    if (workload == "temporary")
        stopifnot(identical(x, n))
}
x <- answer <- NULL
invisible(gc())
retained <- memory()
write.table(data.frame(
    build, trial, workload, n,
    pages = after$worker_pages - before$worker_pages,
    worker_gc = after$worker_collections - before$worker_collections,
    joint_gc = after$joint_collections - before$joint_collections,
    elapsed_ms = 1000 * (as.double(t1) - as.double(t0)),
    cpu_ms = 1000 * sum(cpu[1:2]),
    before_kib = start[["rss"]], returned_kib = finish[["rss"]],
    peak_kib = finish[["peak"]], after_gc_kib = retained[["rss"]]),
    row.names = FALSE, quote = FALSE, sep = ",")
