library(threadpolicy)
options(threads = 2L, warn = 2)
invisible(compiler::enableJIT(0))

# The only reference after rm() is in a worker. Even a young collection
# must see that root after pausing the worker.
gate <- TRUE
fresh <- list(NULL)
read <- function() {
    held <- fresh[[1L]]
    while (!gate) {}
    held
}
control <- background(read)
stopifnot(is.null(wait(control)))
start <- function() {
    job <- background(read)
    while (!resolved(job) && thread_info(job)[["lookups"]] <= thread_info(control)[["lookups"]])
        thread_poll()
    stopifnot(!resolved(job))
    job
}
invisible(gc())
gate <- FALSE
fresh <- list(rep(2.5, 65536L))
jobs <- list(start(), start())
rm(fresh)
before <- thread_info()
for (i in seq_len(3L)) invisible(gc(full = FALSE))
stopifnot(isTRUE(thread_info()$young_collections > before$young_collections),
          isTRUE(thread_info()$joint_collections >= before$joint_collections + 3L),
          isTRUE(thread_info()$gc_wait_seconds >= before$gc_wait_seconds))
before <- thread_info()
invisible(gc())
after <- thread_info()
stopifnot(isTRUE(after$joint_collections > before$joint_collections),
          isTRUE(after$gc_pause_seconds > before$gc_pause_seconds),
          isTRUE(after$park_seconds >= before$park_seconds),
          isTRUE(is.na(thread_info(jobs[[1L]])[["request_seconds"]])))
gate <- TRUE
for (job in jobs) {
    stopifnot(identical(wait(job), rep(2.5, 65536L)))
    info <- thread_info(job)
    stopifnot(info[["requests"]] >= info[["lookups"]],
              info[["request_seconds"]] >= info[["first_request_seconds"]],
              info[["first_request_seconds"]] > 0)
}

# Native code can invalidate the path from a root to a young object.
# Even a young pass must scan the stopped worker after such a callback.
gate <- FALSE
finalized <- FALSE
fresh <- list(new.env(parent = emptyenv()))
fresh[[1L]]$id <- 123L
invisible(reg.finalizer(fresh[[1L]], function(x) finalized <<- TRUE))
job <- start()
before <- thread_info()
native_clear_first(fresh)
stopifnot(isTRUE(thread_info()$native_pause_seconds > before$native_pause_seconds))
before <- thread_info()
invisible(gc(full = FALSE))
stopifnot(thread_info()$joint_collections > before$joint_collections,
          !finalized, is.null(fresh[[1L]]))
gate <- TRUE
stopifnot(identical(wait(job)$id, 123L))

# Interleave private allocation and shared string reads with the
# session's marking and pruning of the CHARSXP table. Also run under Helgrind.
compare <- compiler::cmpfun(function(x) {
    result <- x == "other"
    while (!gate) result <- x == "other"
    result
})
labels <- paste0("live_label_", seq_len(512L))
control <- background(compare, labels)
expected <- wait(control)
gate <- FALSE
job <- background(compare, labels)
while (!resolved(job) && thread_info(job)[["lookups"]] <= thread_info(control)[["lookups"]])
    thread_poll()
stopifnot(!resolved(job))
before <- thread_info()
for (i in 1:8) {
    invisible(paste0(labels, i))
    invisible(gc(full = FALSE))
}
gate <- TRUE
stopifnot(thread_info()$young_collections > before$young_collections,
          identical(wait(job), expected), !any(expected))

collect_frame <- function(fn, change) {
    gate <- FALSE
    producer <- background({ while (!gate) {} })
    while (thread_status(producer) == "queued") thread_poll()
    frame <- new.env(hash = FALSE, parent = emptyenv())
    frame$a <- rep(3.5, 65536L)
    frame$b <- list(42L)
    reader <- background(fn, frame, producer)
    while (!resolved(reader) && !thread_info(reader)[["waiting"]]) thread_poll()
    stopifnot(thread_info(reader)[["waiting"]] == 1)
    change(frame)
    before <- thread_info()
    invisible(gc(full = FALSE))
    invisible(gc())
    gate <- TRUE
    stopifnot(thread_info()$young_collections > before$young_collections,
              thread_info()$joint_collections > before$joint_collections)
    wait(reader)
}

# Both bindings have been read when the worker parks. Keep the values
# and their names across collections after removing the bindings.
apply_frame <- function(e, producer) eapply(e, function(x) { wait(producer); x })
read_frame <- function(e, producer) {
    values <- mget(c("b", "a"), e)
    wait(producer)
    values
}
resume_frame <- function(e, producer) {
    values <- mget(c("b", "none", "a"), e, ifnotfound = list(identity))
    wait(producer)
    values[c("b", "a")]
}
for (fn in list(apply_frame, read_frame, resume_frame, compiler::cmpfun(resume_frame))) {
    result <- collect_frame(fn, function(e) rm(a, b, envir = e))
    stopifnot(identical(result, list(b = list(42L), a = rep(3.5, 65536L))))
}

# The same key on each side of a callback must be read in order.
# Collect with the first value unbound and the callback still waiting.
across_wait <- function(e, producer) {
    missing <- function(key) { wait(producer); gc(); key }
    mget(c("a", "none", "a", "b"), e, ifnotfound = list(missing))
}
for (fn in list(across_wait, compiler::cmpfun(across_wait))) {
    result <- collect_frame(fn, function(e) { e$a <- 42L; e$b <- NULL })
    stopifnot(identical(result, list(a = rep(3.5, 65536L), none = "none",
                                     a = 42L, b = NULL)))
}
cat("Young and full joint collections before and after native writes passed\n")
