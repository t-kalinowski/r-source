library(threadpolicy)
options(threads = 1L, warn = 2)

# The registry holds only weak references to these environments.
finalized <- character()
record <- function(x) finalized <<- c(finalized, x$id)
watched <- function(id) {
    e <- new.env(parent = emptyenv())
    e$id <- id
    reg.finalizer(e, record)
    e
}

# Measure the number of requests through the first read of gate, then
# wait for a refresh in the loop. Both other reads are now in the past.
observe <- function() {
    saved <- list(keep)
    tmp <- discard
    tmp <- NULL
    while (!gate) {}
    function() saved
}
gate <- TRUE
keep <- discard <- NULL
control <- background(observe)
stopifnot(identical(wait(control)(), list(NULL)))
gate <- FALSE
keep <- watched("keep")
discard <- watched("discard")
job <- background(observe)
while (!resolved(job) && thread_info(job)[["lookups"]] <= thread_info(control)[["lookups"]])
    thread_poll()
stopifnot(!resolved(job))
rm(keep, discard)
invisible(gc())
stopifnot(identical(finalized, "discard"), !resolved(job))
gate <- TRUE
answer <- wait(job)
rm(job)
# The handle's finalizer queues the release of its preserved result box.
invisible(gc())
thread_poll()
stopifnot(identical(finalized, "discard"), identical(answer()[[1L]]$id, "keep"))
rm(answer)
invisible(gc())
stopifnot(setequal(finalized, c("keep", "discard")))

# A native call on the session thread can sever the only shared edge
# to an object while a private frame still points to it.
first <- function(x) {
    saved <- x[[1L]]
    while (!gate) {}
    saved
}
control <- background(first, list(NULL))
stopifnot(is.null(wait(control)))
gate <- FALSE
parent <- list(watched("child"))
job <- background(first, parent)
while (!resolved(job) && thread_info(job)[["lookups"]] <= thread_info(control)[["lookups"]])
    thread_poll()
stopifnot(!resolved(job))
native_clear_first(parent)
invisible(gc())
stopifnot(is.null(parent[[1L]]), !"child" %in% finalized)
gate <- TRUE
stopifnot(identical(wait(job)$id, "child"))
rm(job)
invisible(gc())
thread_poll()
invisible(gc())
stopifnot("child" %in% finalized)

# Losing the last future cancels the job. The ordinary evaluator must
# release its arguments even if no one ever waits or pumps the event fd.
spin <- function(value) repeat {}
abandoned <- background(spin, watched("orphan"))
while (thread_status(abandoned) == "queued") {}
rm(abandoned)
invisible(gc())
while (thread_info()$pending) {}
for (i in seq_len(10000L)) invisible(NULL)
invisible(gc())
stopifnot("orphan" %in% finalized)
cat("Session collection follows live worker references through publication\n")
