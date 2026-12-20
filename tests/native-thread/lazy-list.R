options(threads = 2L, warn = 2)
library(threadpolicy)
stopifnot(identical(wait(background(42L)), 42L))
# A worker must never run an unregistered ALTREP method.
visits <- 0L
values <- native_lazy_list(20L, function(i) { visits <<- visits + 1L; i })
problem <- tryCatch(wait(background(values[[1L]])), thread_error = identity)
stopifnot(inherits(problem, "thread_error"),
          grepl("shared ALTREP", conditionMessage(problem)), visits == 0L)

# A list of futures may also be computed on demand.
slow <- background(repeat {})
done <- background(20L)
stopifnot(identical(wait(done), 20L))
handles <- native_lazy_list(3L, function(i) {
    if (i == 1L) return(background(repeat {}))
    invisible(gc())
    if (i == 2L) slow else done
})
stopifnot(wait_any(handles) == 3, cancel(slow),
          inherits(tryCatch(wait(slow), error = identity), "thread_cancelled"))
cat("Temporary ALTREP list elements survive collection during wait_any()\n")
