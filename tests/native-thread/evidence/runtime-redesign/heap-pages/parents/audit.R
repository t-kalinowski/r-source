options(threads = 1L, warn = 2L)
invisible(compiler::enableJIT(0L))
stamp <- function() as.numeric(Sys.time())
child <- function(i) list(i, stamp())
parent <- function(i) {
    start <- stamp()
    job <- background(child, i)
    value <- wait(job)
    list(value[[1L]], start, value[[2L]], stamp(), job)
}
released <- FALSE
gate <- background({ while (!released) {} ; TRUE })
while (thread_status(gate) == "queued") thread_poll()
set.seed(71L)
n <- 1000L
jobs <- lapply(seq_len(n), function(i) background(parent, i))
stopifnot(all(vapply(jobs, thread_status, "") == "queued"))
released <- TRUE
stopifnot(wait(gate))
answers <- lapply(jobs, wait)
stopifnot(identical(vapply(answers, `[[`, 0L, 1L), seq_len(n)))
audit <- function(jobs) {
    totals <- rowSums(vapply(jobs, function(job) {
        thread_info(job)[c("worker", "exclusive", "promoted", "host_calls")]
    }, numeric(4L)))
    print(totals)
    stopifnot(identical(unname(totals), c(n, 0, 0, 0)))
}
audit(jobs)
audit(lapply(answers, `[[`, 5L))
rm(gate, jobs, answers)
invisible(gc())
thread_poll()
stopifnot(thread_info()$pending == 0L, thread_info()$live_tasks == 0L)
