args <- commandArgs(TRUE)
stopifnot(length(args) == 2L, args[[1L]] %in% c("direct", "nested", "loop"))
mode <- args[[1L]]
n <- as.integer(args[[2L]])
stopifnot(n > 0L)
options(threads = 1L, warn = 2L)
invisible(compiler::enableJIT(0L))

parent <- function(i) wait(background(identity, i))
loop <- function(n) {
    values <- integer(n)
    for (i in seq_len(n)) values[i] <- wait(background(identity, i))
    values
}
memory <- function() {
    lines <- readLines("/proc/self/status")
    fields <- match(c("VmSize", "VmRSS", "VmPeak", "VmHWM"), sub(":.*", "", lines))
    as.numeric(sub("^\\S+:\\s*([0-9]+).*", "\\1", lines[fields]))
}
stamp <- function() as.numeric(Sys.time())

# Warm one worker with a single evaluation. No parent has waited yet.
first <- stamp()
answer <- wait(background(identity, 0L))
cold_us <- 1e6 * (stamp() - first)
stopifnot(identical(answer, 0L))
ids <- seq_len(n)
single <- mode == "loop"
fun <- if (mode == "nested") parent else identity
expected <- if (single) ids else as.list(ids)
set.seed(71L)
invisible(runif(6L * (if (single) 1L else n)))
target <- .Random.seed
set.seed(71L)
invisible(gc(reset = TRUE))
thread_poll()
before <- memory()
cpu <- proc.time()
start <- stamp()
# A session wait separates submissions, so parents cannot overlap.
answers <- if (single) wait(background(loop, n)) else
    lapply(ids, function(i) wait(background(fun, i)))
elapsed <- 1000 * (stamp() - start)
cpu <- 1000 * (proc.time() - cpu)[1:2]
after <- memory()
pool <- thread_info()
stopifnot(identical(answers, expected), identical(.Random.seed, target),
          pool$workers == 1L, pool$pending == 0L, pool$exclusive_jobs == 0,
          pool$host_calls == 0, pool$promoted_jobs == 0)
rm(answers)
invisible(gc())
thread_poll()
idle <- memory()
stopifnot(thread_info()$pending == 0L, thread_info()$live_tasks == 0L,
          all(is.finite(c(before, after, idle))))
write.csv(data.frame(cold_us, burst_ms = elapsed, cpu_ms = sum(cpu), system_ms = cpu[[2L]],
    before_vm_kib = before[1L], before_rss_kib = before[2L],
    after_vm_kib = after[1L], after_rss_kib = after[2L],
    peak_vm_kib = after[3L], peak_kib = after[4L],
    idle_vm_kib = idle[1L], idle_kib = idle[2L],
    held_vm_kib = idle[1L] - before[1L], held_rss_kib = idle[2L] - before[2L]),
    row.names = FALSE)

stopifnot(any(endsWith(readLines("/proc/self/maps"),
                       normalizePath(Sys.getenv("EXPECTED_LIBR"), mustWork = TRUE))))
