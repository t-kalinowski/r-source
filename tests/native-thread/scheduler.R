options(threads = 1L, warn = 2)

collect <- function() {
    gc()
    thread_poll()
    thread_info()$live_tasks
}
stopifnot(identical(collect(), 0L))

# Keep the only worker occupied. Remove arbitrary jobs from both the ready
# queue and a predecessor's waiting list, then let the survivors proceed.
blocker <- background(repeat {})
while (thread_status(blocker) == "queued") {}
root <- background(20L)
children <- lapply(1:1000, function(i) then(root, function(n, k) n + k, i))
jobs <- lapply(1:1000, function(i) background(i))
gone <- c(1L, seq.int(2L, 998L, 2L), 1000L)
keep <- setdiff(1:1000, gone)
stopifnot(all(vapply(children[gone], cancel, FALSE)),
          all(vapply(jobs[gone], cancel, FALSE)),
          identical(collect(), 2002L),
          thread_info()$pending == 2L + 2L * length(keep))
children <- children[keep]
jobs <- jobs[keep]
rm(root)
stopifnot(identical(collect(), 2L + 2L * length(keep)), cancel(blocker))
stopifnot(identical(vapply(children, wait, 0L), 20L + keep),
          identical(vapply(jobs, wait, 0L), keep),
          thread_info()$pending == 0L)
rm(blocker, children, jobs)
stopifnot(identical(collect(), 0L))

# Hold only the final handle. Releasing its dependency chain must neither
# prematurely discard a result nor retain all the task records.
last <- background(0L)
for (i in 1:1000) last <- then(last, function(x) x + 1L)
stopifnot(identical(wait(last), 1000L), identical(collect(), 1L))
rm(last)
stopifnot(identical(collect(), 0L))
cat("Task lifetimes, queued cancellation, fan-out and chains passed\n")
