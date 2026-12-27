# Repair missing local IDs from a secondary catalogue. The loader may
# allocate on the caller while the rest of the map continues normally.
args <- commandArgs(TRUE)
width <- as.integer(args[1L])
phase <- args[2L]
stopifnot(length(args) == 2L, width %in% c(2L,5L), phase %in% c("lazy","ready"))
options(threads = width, warn = 2L)
invisible(compiler::enableJIT(0L))
invisible(gc.time(TRUE))
n <- 262144L
rows <- seq_len(n) + 0L
missing_ids <- seq.int(1L, n, by = 1024L)
expected <- rows
expected[missing_ids] <- 2L * rows[missing_ids] + 17L
rows[missing_ids] <- -2L * rows[missing_ids]
repair <- compiler::cmpfun(function(i, catalogue) {
    if (i < 0L) catalogue[[-i]] else i
})
stopifnot(identical(mtlapply(c(-1L, 2L), repair, catalogue = list(9L)), list(9L, 2L)))
loads <- 0L
first <- last <- load_ms <- load_gc_ms <- NULL
load_catalogue <- function() {
    loads <<- loads + 1L
    first <<- thread_info()
    initial <- gc.time()
    begin <- Sys.time()
    value <- as.list(seq_len(2L * n) + 17L)
    load_ms <<- 1000 * (as.double(Sys.time()) - as.double(begin))
    load_gc_ms <<- 1000 * (gc.time() - initial)[3L]
    last <<- thread_info()
    value
}
if (phase == "ready") cached <- load_catalogue()
set.seed(47L)
invisible(runif(6L))
target <- .Random.seed
set.seed(47L)
invisible(gc())
before <- thread_info()
cpu <- proc.time()
begin <- Sys.time()
answer <- if (phase == "lazy") {
    mtlapply(rows, repair, catalogue = load_catalogue())
} else {
    mtlapply(rows, repair, catalogue = cached)
}
elapsed <- as.double(Sys.time()) - as.double(begin)
used <- sum((proc.time() - cpu)[1:2])
after <- thread_info()
stopifnot(loads == 1L, identical(.Random.seed, target),
          (first$pending > 0L) == (phase == "lazy"),
          (last$pending > 0L) == (phase == "lazy"),
          after$live_tasks == 0L, length(answer) == n, is.null(names(answer)))
invisible(gc())
for (lo in seq.int(1L, n, 4096L)) {
    idx <- lo:(lo + 4095L)
    stopifnot(identical(answer[idx], as.list(expected[idx])))
}
write.csv(data.frame(
    phase, width, n, lookups = length(missing_ids), loads,
    elapsed_ms = 1000 * elapsed, cpu_ms = 1000 * used,
    joint = after$joint_collections - before$joint_collections,
    young = after$young_collections - before$young_collections,
    worker_gc = after$worker_collections - before$worker_collections,
    wait_ms = 1000 * (after$gc_wait_seconds - before$gc_wait_seconds),
    pause_ms = 1000 * (after$gc_pause_seconds - before$gc_pause_seconds),
    load_ms, load_gc_ms,
    load_joint = last$joint_collections - first$joint_collections,
    load_young = last$young_collections - first$young_collections,
    load_wait_ms = 1000 * (last$gc_wait_seconds - first$gc_wait_seconds),
    load_pause_ms = 1000 * (last$gc_pause_seconds - first$gc_pause_seconds),
    tasks_before = first$live_tasks, tasks_after = last$live_tasks
), row.names = FALSE)
dll <- normalizePath(Sys.getenv("EXPECTED_LIBR"), mustWork = TRUE)
stopifnot(any(endsWith(readLines("/proc/self/maps"), dll)))
cat("Loaded", dll, "\n")
