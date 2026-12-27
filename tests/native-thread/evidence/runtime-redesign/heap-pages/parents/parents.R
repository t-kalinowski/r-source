# Run each mode in a fresh R process.
args <- commandArgs(TRUE)
stopifnot(length(args) == 2L, args[[1L]] %in% c("queue", "overlap"))
mode <- args[[1L]]
n <- as.integer(args[[2L]])
stopifnot(n >= 1L)
options(threads = 1L, warn = 2L)
invisible(compiler::enableJIT(0L))

stamp <- function() as.numeric(Sys.time())
memory <- function() {
    lines <- readLines("/proc/self/status")
    field <- match(c("VmRSS", "VmHWM"), sub(":.*", "", lines))
    as.numeric(sub("^\\S+:\\s*([0-9]+).*", "\\1", lines[field]))
}
parent <- function(i) wait(background(identity, i))
if (mode == "overlap") {
    child <- function(i) list(i, stamp())
    parent <- function(i) {
        start <- stamp()
        value <- wait(background(child, i))
        list(value[[1L]], start, value[[2L]], stamp())
    }
}

# Each parent draws its child's seed from its own private stream.
set.seed(71L)
invisible(runif(6L * (1L + n)))
expected <- .Random.seed
set.seed(71L)
released <- FALSE
gate <- background({ while (!released) {} ; TRUE })
while (thread_status(gate) == "queued") thread_poll()
stopifnot(thread_status(gate) == "running")
ids <- seq_len(n)
jobs <- lapply(ids, function(i) background(parent, i))
invisible(gc(reset = TRUE))
thread_poll()
stopifnot(thread_info()$pending == n + 1L, identical(.Random.seed, expected),
          all(vapply(jobs, thread_status, "") == "queued"))

before <- memory()
cpu <- proc.time()
t0 <- stamp()
released <- TRUE
done <- wait(gate)
answers <- lapply(jobs, wait)
elapsed <- 1000 * (stamp() - t0)
usage <- proc.time() - cpu
after <- memory()
# Only this gate, the parents and their children ran in the fresh pool.
pool <- thread_info()
stopifnot(done, identical(.Random.seed, expected), pool$pending == 0L,
          pool$workers == 1L, pool$exclusive_jobs == 0,
          pool$host_calls == 0, pool$promoted_jobs == 0)
if (mode == "overlap") {
    # The child stamp precedes publication. The parent stamp follows
    # resumption, so their gap includes both handoff and scheduling.
    starts <- vapply(answers, `[[`, 0, 2L)
    returns <- vapply(answers, `[[`, 0, 3L)
    ends <- vapply(answers, `[[`, 0, 4L)
    stopifnot(all(starts < returns), all(returns < ends),
              !anyDuplicated(c(starts, returns, ends)))
    starts <- sort(starts)
    children <- findInterval(starts, sort(returns))
    resumed <- findInterval(starts, sort(ends))
    result <- data.frame(parents = n, peak_open = max(ids - resumed),
                         starts_before_child = sum(ids - 1L > children),
                         starts_during_handoff = sum(children > resumed))
    answers <- lapply(answers, `[[`, 1L)
}
stopifnot(identical(answers, as.list(ids)))
rm(gate, jobs, answers)
reclaim <- stamp()
invisible(gc())
thread_poll()
reclaim <- 1000 * (stamp() - reclaim)
stopifnot(thread_info()$pending == 0L, thread_info()$live_tasks == 0L)
if (mode == "queue") {
    result <- data.frame(parents = n, drain_ms = elapsed,
                         cpu_ms = 1000 * sum(usage[1:2]), queued_kib = before[1L],
                         drained_kib = after[1L], peak_kib = after[2L],
                         reclaim_ms = reclaim, idle_kib = memory()[1L])
}
write.csv(result, row.names = FALSE)
