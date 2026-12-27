options(threads = 1L, warn = 2, worker.answer = 1L,
        worker.remove = "before", warnPartialMatchDollar = FALSE)

# Package code, R code and the session all read the same options.
library(nativecompat)
native_read <- function() {
    options(warn = 1L)
    list(native_option(quote(warn)), getOption("warn"),
         native_option(quote(worker.answer)), native_option(quote(worker.absent)))
}
reader <- background(native_read)
stopifnot(identical(wait(reader), list(1L, 1L, 1L, NULL)),
          thread_info(reader)[["native_calls"]] == 3,
          identical(native_option(quote(warn)), 1L), identical(getOption("warn"), 1L))
options(warn = 2L)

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

# A warm option read returns the same live objects as getOption() in
# the session, including from a registered C routine.
inspect <- function(i) {
    list(getOption("worker.object"), native_option(quote(worker.object)),
         getOption("worker.remove", i), getOption("digits"))
}
expected <- lapply(1:12, inspect)
stopifnot(identical(mtlapply(1:12, inspect), expected))
before <- thread_info()$session_requests
stopifnot(identical(mtlapply(1:12, inspect), expected),
          thread_info()$session_requests == before)

jobs <- lapply(1:6, function(i) background(getOption("worker.vector")))
for (job in jobs) {
    stopifnot(identical(wait(job), getOption("worker.vector")),
              thread_info(job)[["peak_heap_bytes"]] < 8 * length(getOption("worker.vector")))
}
stopifnot(identical(wait(background(getOption("worker.object"))), e))
updated <- background({
    x <- getOption("worker.vector")
    x[[1L]] <- 42
    x[[1L]]
})
stopifnot(identical(wait(updated), 42), getOption("worker.vector")[[1L]] == 0)

# Assign, read and remove options using the ordinary name and list forms.
# The return value is the previous setting and can restore it from either side.
change <- function(e) {
    before <- options(worker.answer = list(e, 1:4), worker.created = NULL)
    list(before, options("worker.answer"), options()$worker.answer,
         getOption("worker.created", 99L))
}
for (fn in list(change, compiler::cmpfun(change))) {
    old <- .Options
    job <- background(fn, e)
    answer <- wait(job)
    original <- list(worker.answer = 2L, worker.created = 4L)
    replacement <- list(e, 1:4)
    stopifnot(identical(answer, list(original, list(worker.answer = replacement),
                                     replacement, 99L)),
              identical(getOption("worker.answer"), replacement),
              identical(old$worker.answer, 2L), identical(old$worker.created, 4L))
    restore <- background(options, original)
    stopifnot(identical(withVisible(wait(restore)),
                        withVisible(invisible(list(worker.answer = replacement,
                                                   worker.created = NULL)))),
              identical(options("worker.answer", "worker.created"), original))
}
digits <- getOption("digits")
invalid <- function() tryCatch(options(digits = -1L), error = conditionMessage)
stopifnot(identical(wait(background(invalid)), invalid()),
          identical(getOption("digits"), digits))
bad <- background({options(worker.committed = TRUE); stop("after setting option")})
stopifnot(inherits(tryCatch(wait(bad), error = identity), "thread_error"),
          isTRUE(getOption("worker.committed")))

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

# A policy added by the caller applies to the very next future. Let
# that worker restore the old policy for the caller's next map.
set.seed(77L)
invisible(mtlapply(1L, identity))
seed <- .Random.seed
saved <- options(threads.rng = "explicit")
invisible(wait(background(options, saved)))
stopifnot(identical(.Random.seed, seed))
invisible(gc())
invisible(mtlapply(1L, identity))
stopifnot(!identical(.Random.seed, seed))
cat("Session option lookup and borrowed option lists passed\n")
