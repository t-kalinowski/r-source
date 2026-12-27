# Use a fresh R session. Setting a width must not start the pool.
options(threads = 2L, warn = 2L)
stopifnot(thread_info()$workers == 0L)
after_fork <- function(expr) {
    message <- tryCatch({ force(expr); "" }, error = conditionMessage)
    stopifnot(grepl("after fork", message, fixed = TRUE))
}
collect <- function(job) {
    value <- parallel::mccollect(job)[[1L]]
    if (inherits(value, "try-error")) stop(value)
    stopifnot(identical(value, TRUE))
}

# A child can start a pool if its parent hasn't started one. A later
# fork from that child must not reuse it.
child <- parallel::mcparallel({
    stopifnot(thread_info()$workers == 0L,
              identical(mtlapply(1:2, identity), list(1L, 2L)))
    child_job <- background(42L)
    stopifnot(identical(wait(child_job), 42L))
    # A nested child exits before parallel's session finalizer can run.
    # Ask parallel to clean up its own children after collecting both
    # answers, even under tools that delay SIGUSR1 across a fork.
    nested <- parallel::mclapply(1:2, function(i) {
        after_fork(wait(child_job))
        after_fork(thread_info())
        Sys.getpid()
    }, mc.cores = 2L, mc.preschedule = FALSE, mc.silent = TRUE,
       mc.cleanup = tools::SIGKILL)
    pids <- vapply(nested, identity, integer(1L))
    stopifnot(length(pids) == 2L, !anyDuplicated(pids), !Sys.getpid() %in% pids)
    stopifnot(identical(wait(child_job), 42L),
              identical(wait(background(21L * 2L)), 42L))
    TRUE
}, silent = TRUE)
collect(child)
stopifnot(thread_info()$workers == 0L)
cat("A child started an independent pool before parent startup\n")

# One running future and one queued future must survive attempts to
# read or cancel them in the child, including finalization in that child.
options(threads = 1L)
done <- background(42L)
stopifnot(identical(wait(done), 42L))
block <- background(repeat {})
while (thread_status(block) == "queued") {}
queued <- background(6L * 7L)
stopifnot(thread_status(queued) == "queued")
events <- thread_events()
events$add(queued, "queued")
child <- parallel::mcparallel({
    options(threads = 2L)
    after_fork(thread_info())
    after_fork(thread_poll())
    after_fork(thread_event_fd())
    after_fork(background(1L))
    after_fork(mtlapply(1:2, identity))
    after_fork(wait(done))
    after_fork(resolved(queued))
    after_fork(thread_status(block))
    after_fork(cancel(block))
    after_fork(wait_any(list(done, queued)))
    after_fork(then(done, identity))
    after_fork(thread_events())
    after_fork(events$poll())
    after_fork(events$pending())
    after_fork(events$add(done, TRUE))
    rm(events, done, block, queued)
    invisible(gc())
    after_fork(thread_info())
    TRUE
}, silent = TRUE)
collect(child)
stopifnot(identical(wait(done), 42L),
          thread_status(block) == "running", thread_status(queued) == "queued",
          events$pending() == 1L, !length(events$poll()),
          cancel(block),
          inherits(tryCatch(wait(block), error = identity), "thread_cancelled"),
          identical(wait(queued), 42L), identical(events$poll(), list("queued")),
          events$pending() == 0L)
options(threads = 2L)
stopifnot(identical(mtlapply(1:2, identity), list(1L, 2L)),
          identical(wait(background(21L * 2L)), 42L))
cat("Fork rejection preserved parent jobs, cancellation and events\n")
