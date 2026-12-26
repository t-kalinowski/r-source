# Run this public-API check inside an RStudio session or Positron's Ark kernel.
result_file <- Sys.getenv("R_NATIVE_TEST_OUTPUT")
expected_home <- Sys.getenv("R_NATIVE_TEST_HOME")
tryCatch({
    stopifnot(nzchar(result_file), nzchar(expected_home),
              identical(normalizePath(R.home(), mustWork = TRUE),
                        normalizePath(expected_home, mustWork = TRUE)))
    options(threads = 8L, warn = 2L)
    x <- rep(2, 100000L)
    first <- background(identity, x)
    x[[1L]] <- 7
    stopifnot(identical(wait(first), rep(2, 100000L)),
              thread_info(first)[["peak_heap_bytes"]] < 8 * length(x))

    f <- background(sum(x))
    g <- then(f, function(value) value + 1)
    stopifnot(identical(wait(g), 200006), identical(wait(f), 200005))
    work <- function(i) {
        total <- 0L
        for (j in seq_len(100000L)) total <- total + (j %% 31L)
        total + i
    }
    stopifnot(identical(mtlapply(1:12, work), lapply(1:12, work)),
              thread_info()$workers == 8L)
    writeLines("EMBED_PASS", result_file)
}, error = function(e) {
    # The driver checks this file in both hosts. An uncaught R error in
    # rsession --run-script can hide the failure behind a process crash.
    writeLines(paste("EMBED_FAIL", conditionMessage(e)), result_file)
})
