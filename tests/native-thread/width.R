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
stopifnot(wait(background(1L)) == 1L, thread_info()$workers == 2L)
cat("Thread counts validated consistently before pool creation\n")
