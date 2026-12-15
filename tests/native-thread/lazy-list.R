options(threads = 2L, warn = 2)
library(threadpolicy)
stopifnot(identical(wait(background(42L)), 42L))
visits <- integer()
released <- FALSE
release <- function(e) released <<- TRUE
values <- native_lazy_list(20L, function(i) {
    stopifnot(!released)
    visits <<- c(visits, i)
    e <- new.env(parent = emptyenv())
    e$id <- i
    e$self <- e
    reg.finalizer(e, release)
    e
})
submit <- function() {
    # Collect between requests for temporary list elements.
    old <- gctorture2(5L)
    on.exit(gctorture2(old))
    background(values)
}
job <- submit()
out <- wait(job)
stopifnot(identical(visits, 1:20), identical(vapply(out, function(e) e$id, 0L), 1:20),
          all(vapply(out, function(e) identical(e, e$self), FALSE)))
invisible(gc())
stopifnot(released)

# A list of futures may also be computed on demand.
slow <- background(repeat {})
done <- background(20L)
stopifnot(identical(wait(done), 20L))
handles <- native_lazy_list(2L, function(i) if (i == 1L) slow else done)
stopifnot(wait_any(handles) == 2, cancel(slow),
          inherits(tryCatch(wait(slow), error = identity), "thread_cancelled"))
cat("Temporary ALTREP list elements survive capture and collection\n")
