# Ten callbacks need the same argument. Hold the next inputs until
# there is one more admitted runner per worker. No callback can have
# finished, so all ten readers must have given up their worker slots.
args <- commandArgs(TRUE)
width <- as.integer(args[1L])
n <- as.integer(args[2L])
phase <- args[3L]
stopifnot(length(args) == 3L, width %in% c(2L, 5L),
          n %in% c(16384L, 32768L), phase %in% c("drop", "keep"))
options(threads = width, warn = 2L)
invisible(compiler::enableJIT(0L))
invisible(gc.time(TRUE))
rss <- function() {
    lines <- readLines("/proc/self/status")
    row <- lines[startsWith(lines, "VmRSS:")]
    as.double(strsplit(row, "[[:space:]]+")[[1L]][2L])
}
calls <- 12L
rows <- seq_len(n) + 0L
expected <- as.list(rows + 1L)
released <- FALSE
advance <- compiler::cmpfun(function(i, offset) {
    if (i <= 10L) return(i + offset)
    if (i <= 15L) while (!released) {}
    i + 1L
})
stopifnot(identical(mtlapply(16:20, advance), as.list(17:21)))
set.seed(47L)
invisible(runif(6L * calls))
target <- .Random.seed
set.seed(47L)
saved <- vector("list", calls)
measurements <- vector("list", calls)
loads <- 0L
initial <- gc()
baseline_kib <- rss()
for (k in seq_len(calls)) {
    released <- FALSE
    before <- thread_info()
    stopifnot(before$live_tasks == 0L, before$pending == 0L)
    started_gc <- gc.time()
    cpu <- proc.time()
    started <- Sys.time()
    answer <- mtlapply(rows, advance, offset = {
        loads <- loads + 1L
        while ((admitted <- thread_info()$live_tasks) < 10L + width)
            thread_poll()
        released <- TRUE
        1L
    })
    elapsed <- as.double(Sys.time()) - as.double(started)
    used <- sum((proc.time() - cpu)[1:2])
    gc_elapsed <- (gc.time() - started_gc)[3L]
    after <- thread_info()
    stopifnot(loads == k, admitted == 10L + width, released,
              after$live_tasks == 0L, after$pending == 0L,
              identical(answer, expected))
    if (phase == "keep") saved[[k]] <- answer
    answer <- NULL
    measurements[[k]] <- data.frame(
        phase, width, n, k, loads, admitted,
        elapsed_ms = 1000 * elapsed, cpu_ms = 1000 * used,
        joint = after$joint_collections - before$joint_collections,
        young = after$young_collections - before$young_collections,
        worker_gc = after$worker_collections - before$worker_collections,
        worker_pages = after$worker_pages - before$worker_pages,
        wait_ms = 1000 * (after$gc_wait_seconds - before$gc_wait_seconds),
        pause_ms = 1000 * (after$gc_pause_seconds - before$gc_pause_seconds),
        session_gc_ms = 1000 * gc_elapsed)
}
stopifnot(identical(.Random.seed, target))
end_kib <- rss()
retained <- gc()
kept_kib <- rss()
if (phase == "keep")
    for (k in seq_len(calls)) stopifnot(identical(saved[[k]], expected))
saved <- NULL
final <- gc()
dropped_kib <- rss()
thread_poll()
stopifnot(identical(mtlapply(1:4, identity), as.list(1:4)),
          thread_info()$pending == 0L, thread_info()$live_tasks == 0L)
write.csv(data.frame(do.call(rbind, measurements), baseline_kib, end_kib,
                     kept_kib, dropped_kib,
                     baseline_ncells = initial[1L, "used"], baseline_vcells = initial[2L, "used"],
                     kept_ncells = retained[1L, "used"], kept_vcells = retained[2L, "used"],
                     dropped_ncells = final[1L, "used"], dropped_vcells = final[2L, "used"]),
          row.names = FALSE)
dll <- normalizePath(Sys.getenv("EXPECTED_LIBR"), mustWork = TRUE)
stopifnot(any(endsWith(readLines("/proc/self/maps"), dll)))
cat("Loaded", dll, "\n")
