# Run with startup GLIBC_TUNABLES sufficient for eight isolated libR instances.
options(warn = 2)
args <- commandArgs(trailingOnly = TRUE)
iterations <- if (length(args)) as.integer(args[[1L]]) else 1000000L
repeats <- 3L
jobs <- 8L
work <- function(id, n) {
    value <- 0
    for (i in seq_len(n)) value <- value + (i %% 97L)
    value + id
}
memory <- function() {
    if (!file.exists("/proc/self/status")) return(c(rss_kb = NA_real_, peak_rss_kb = NA_real_))
    lines <- readLines("/proc/self/status", warn = FALSE)
    get <- function(key) {
        value <- lines[startsWith(lines, paste0(key, ":"))]
        if (!length(value)) NA_real_ else as.double(sub(paste0("^", key, ":\\s*([0-9]+).*"), "\\1", value))
    }
    c(rss_kb = get("VmRSS"), peak_rss_kb = get("VmHWM"))
}
# Main interpreter uses its default JIT, as an ordinary serial user would.
reference <- lapply(seq_len(jobs), work, n = iterations)
records <- list()
add <- function(kind, threads, repetition, timing, info = NULL) {
    mem <- memory()
    records[[length(records) + 1L]] <<- data.frame(
        kind = kind, threads = threads, repetition = repetition,
        user = timing[["user.self"]], system = timing[["sys.self"]],
        elapsed = timing[["elapsed"]], rss_kb = mem[["rss_kb"]],
        peak_rss_kb = mem[["peak_rss_kb"]]
    )
}
for (iteration in seq_len(repeats)) {
    timing <- system.time(value <- lapply(seq_len(jobs), work, n = iterations))
    stopifnot(identical(value, reference))
    add("main_lapply_default_jit", 0L, iteration, timing)
}
for (threads in c(1L, 2L, 4L, 8L)) {
    message("Benchmarking ", threads, " workers")
    options(threads = threads)
    timing <- system.time(stopifnot(identical(wait(background(1L + 1L)), 2L)))
    add("pool_growth_and_first_job", threads, 1L, timing)
    # Warm the whole pool; startup and first-use effects are outside timed scaling.
    value <- mtlapply(seq_len(jobs), work, n = iterations)
    stopifnot(identical(value, reference))
    for (iteration in seq_len(repeats)) {
        timing <- system.time(value <- mtlapply(seq_len(jobs), work, n = iterations))
        stopifnot(identical(value, reference))
        add("mtlapply_ordinary_loop", threads, iteration, timing)
    }
    tiny <- function(i) i + 1L
    invisible(mtlapply(seq_len(32L), tiny))
    for (iteration in seq_len(repeats)) {
        timing <- system.time(value <- mtlapply(seq_len(200L), tiny))
        stopifnot(identical(value, lapply(seq_len(200L), tiny)))
        add("mtlapply_200_tiny_jobs", threads, iteration, timing)
    }
}
message("Benchmark complete")
write.csv(do.call(rbind, records), stdout(), row.names = FALSE)
cat("\n# Benchmark parameters\n")
print(list(iterations = iterations, jobs = jobs, repeats = repeats,
           main_jit_environment = Sys.getenv("R_ENABLE_JIT", unset = "default"),
           worker_jit = 0L, pool_info = thread_info()))
cat("\n# Session\n")
print(sessionInfo())
