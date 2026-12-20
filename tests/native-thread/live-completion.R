library(threadpolicy)
options(threads = 1L, warn = 2)

# A replacement handler defers session work. A zero-lookup identity call
# can finish on its own. Once the next job starts, its predecessor has
# necessarily left the evaluator, but the session still owns the handoff.
echo <- function(x) x
block <- background(repeat {})
while (thread_status(block) == "queued") {}
first <- background(echo, rep(2.5, 8192))
second <- background(echo, 2L)
dropped <- background(echo, 3L)
events <- thread_events()
events$add(first, "first")
events$add(dropped, "dropped")
done <- thread_event_fd(first)
cancelled <- thread_event_fd(dropped)
x <- c(1, 2, 3)
withCallingHandlers(x[1:3] <- c(7, 8), warning = function(w) {
    stopifnot(cancel(dropped), cancel(block))
    while (is.na(thread_info(second)[["worker"]])) {}
    invisible(gc())
    stopifnot(!native_readable(done), !native_readable(cancelled),
              !resolved(first), !resolved(dropped), !length(events$poll()))
    invokeRestart("muffleWarning")
})
thread_poll()
stopifnot(native_readable(done), native_readable(cancelled),
          resolved(first), thread_status(dropped) == "cancelled",
          identical(sort(unlist(events$poll())), c("dropped", "first")),
          wait_any(list(second, first, dropped)) == 3,
          wait_any(list(second, first)) == 2,
          identical(wait(first), rep(2.5, 8192)), identical(wait(second), 2L))
# The queued task was cancelled before the running blocker. Both the
# session and another worker must report the same first completion.
mixed <- list(dropped, block, first)
selector <- background(wait_any, mixed)
stopifnot(identical(wait_any(mixed), 1), identical(wait(selector), 1))
cat("Direct completion and cancellation are visible only after publication\n")
