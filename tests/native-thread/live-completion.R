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

# Force this worker to reuse its allocation area before the session
# can publish any results. The pending closures and their environments
# must remain roots through successive young and joint collections.
make_closure <- compiler::cmpfun(function(i) function() i)
before <- thread_info()
block <- background(repeat {})
while (thread_status(block) == "queued") {}
jobs <- lapply(1:64, function(i) background(make_closure, i))
last <- background(repeat {})
withCallingHandlers(x[1:3] <- c(7, 8), warning = function(w) {
    stopifnot(cancel(block))
    while (is.na(thread_info(last)[["worker"]])) {}
    for (i in 1:3) {
        invisible(gc(full = FALSE))
        invisible(gc())
        stopifnot(!any(vapply(jobs, resolved, FALSE)))
    }
    stopifnot(cancel(last))
    invokeRestart("muffleWarning")
})
closures <- lapply(jobs, wait)
stopifnot(thread_info()$worker_pages - before$worker_pages < length(jobs))
rm(jobs)
invisible(gc())
stopifnot(identical(lapply(closures, function(f) f()), as.list(1:64)))
cat("Pending closures survive allocation and collection before publication\n")

# Hold two answers that fit separately but exceed the vector limit
# together. One should fit. An unrelated result must still be available.
per_mb <- 1048576 / 8
report <- gc()
limit <- ceiling(report["Vcells", "gc trigger"] / per_mb)
stopifnot(mem.maxVSize(limit) == limit)
n <- as.integer(0.6 * (limit * per_mb - report["Vcells", "used"]))
block <- background(repeat {})
while (thread_status(block) == "queued") {}
pair <- list(background(vector, "double", n), background(vector, "double", n))
small <- background(echo, 42L)
last <- background(repeat {})
withCallingHandlers(x[1:3] <- c(7, 8), warning = function(w) {
    stopifnot(cancel(block))
    while (is.na(thread_info(last)[["worker"]])) {}
    invisible(gc())
    stopifnot(!any(vapply(pair, resolved, FALSE)), cancel(last))
    invokeRestart("muffleWarning")
})
stopifnot(identical(wait(small), 42L))
values <- lapply(pair, function(job) tryCatch(wait(job), error = identity))
failed <- vapply(values, inherits, FALSE, "thread_error")
stopifnot(sum(failed) == 1L, length(values[[which(!failed)]]) == n,
          grepl("mem.maxVSize()", conditionMessage(values[[which(failed)]]), fixed = TRUE))
cat("Collecting pending answers rejects only the excess result\n")
