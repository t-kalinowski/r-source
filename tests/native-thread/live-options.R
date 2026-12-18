options(threads = 1L, threads.direct = TRUE, warn = 2, worker.answer = 1L,
        worker.remove = "before", warnPartialMatchDollar = FALSE)

# Package code should see the same option as getOption() in its interpreter.
library(nativecompat)
native_read <- function() {
    options(warn = 1L)
    list(native_option(quote(warn)), getOption("warn"),
         native_option(quote(worker.answer)), native_option(quote(worker.absent)))
}
reader <- background(native_read)
stopifnot(identical(wait(reader), list(1L, 1L, 1L, NULL)),
          thread_info(reader)[["native_calls"]] == 3,
          identical(native_option(quote(warn)), 2L))

# A supplied pairlist is a value. The name and getOption() are read
# when the worker executes. Occupy the only slot to order the change.
spin <- function() repeat {}
gate <- background(spin)
while (thread_status(gate) == "queued") {}
saved <- background(identity, .Options)
read <- function() {
    list(.Options$worker.answer, getOption("worker.answer", stop("forced")),
         getOption("worker.remove", 9L), getOption("worker.created"),
         list(answer = 3L)$ans)
}
late <- background(read)
changed <- options(worker.answer = 2L, "worker.answer", worker.remove = NULL,
                   worker.created = 4L, warnPartialMatchDollar = TRUE)
stopifnot(identical(changed[[1L]], 1L), identical(changed[[2L]], 2L),
          identical(changed[[3L]], "before"), cancel(gate))
old <- wait(saved)
stopifnot(identical(old$worker.answer, 1L),
          identical(old$worker.remove, "before"), is.null(old$worker.created))
stopifnot(identical(wait(late), list(2L, 2L, 9L, 4L, 3L)))

options(threads = 3L, warnPartialMatchDollar = FALSE)
e <- new.env()
options(worker.object = e, worker.vector = numeric(1000000L))
jobs <- lapply(1:6, function(i) background(getOption("worker.vector")))
for (job in jobs) {
    stopifnot(identical(wait(job), getOption("worker.vector")),
              thread_info(job)[["adopted_bytes"]] == 0)
}
stopifnot(identical(wait(background(getOption("worker.object"))), e))
updated <- background({
    x <- getOption("worker.vector")
    x[[1L]] <- 42
    x[[1L]]
})
bad <- tryCatch(wait(background(options(worker.answer = 0L))), error = identity)
stopifnot(identical(wait(updated), 42), getOption("worker.vector")[[1L]] == 0,
          inherits(bad, "thread_error"), getOption("worker.answer") == 2L)

# New and removed options change links in the pairlist. A reader keeping
# the original list alive must see an intact list through a full GC.
inspect <- function(opts) {
    for (i in 1:1000) if (opts$worker.answer != 2L) stop("changed")
    opts$worker.answer
}
readers <- lapply(1:3, function(i) background(inspect, .Options))
for (i in 1:30) options(worker.answer = i, scratch = i, scratch = NULL)
invisible(gc())
for (job in readers) stopifnot(identical(wait(job), 2L))
stopifnot(thread_info()$snapshot_workers == 0L)
cat("Session option lookup and borrowed option lists passed\n")
