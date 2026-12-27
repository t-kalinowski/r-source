options(warn = 2)
# All submission paths validate the same setting before starting a pool.
for (bad in list(TRUE, "2", 2.5, 0L, 9, NA_integer_, Inf, NaN,
                 numeric(), 1:2, factor("one"), list(2L))) {
    options(threads = bad)
    for (submit in list(function() background(1L),
                        function() thread_event_fd(),
                        function() mtlapply(1:2, identity))) {
        caught <- tryCatch(submit(), error = identity)
        stopifnot(inherits(caught, "error"),
                  grepl("options(threads=)", conditionMessage(caught), fixed = TRUE))
    }
}
stopifnot(thread_info()$workers == 0L)
options(threads = 2)
stopifnot(thread_info()$workers == 0L, wait(background(1L)) == 1L,
          thread_info()$workers == 2L)

# A worker can increase the width. The change must admit the queued
# job without another submission.
options(threads = 1L)
gate <- new.env(parent = emptyenv())
first <- background({
    while (is.null(gate$start)) {}
    gate$old <- options(list(threads = 3L))$threads
    while (is.null(gate$finish)) {}
    42L
})
while (thread_status(first) == "queued") thread_poll()
second <- background({ gate$finish <- TRUE; 1L })
stopifnot(thread_status(second) == "queued")
options(threads = 9L)
invalid <- tryCatch(background(1L), error = identity)
stopifnot(inherits(invalid, "error"),
          grepl("options(threads=)", conditionMessage(invalid), fixed = TRUE))
options(threads = 1L)
gate$start <- TRUE
while (is.null(gate$old) && !resolved(first)) thread_poll()
stopifnot(identical(gate$old, 1L), thread_info()$workers == 3L,
          identical(wait(first), 42L), identical(wait(second), 1L))
cat("Thread counts validated on submission and updated during execution\n")
