# Run this public-API check inside an RStudio session or Positron's Ark kernel.
result_file <- Sys.getenv("R_NATIVE_TEST_OUTPUT")
tryCatch({
    stopifnot(nzchar(result_file), grepl("r-native-threads", R.home(), fixed = TRUE))
    options(threads = 8L, threads.direct = FALSE, warn = 2L)
    x <- rep(2, 100000L)
    first <- background(x)
    memory <- thread_info(first)
    if (identical(Sys.getenv("R_NATIVE_TEST_KIND"), "ark"))
        stopifnot(memory[["input_shared_bytes"]] == 0,
                  memory[["input_snapshot_bytes"]] >= 8 * length(x))
    x[[1L]] <- 7
    stopifnot(identical(wait(first), rep(2, 100000L)))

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
    writeLines(c("EMBED_PASS", paste("shared_bytes", memory[["input_shared_bytes"]]),
                 paste("snapshot_bytes", memory[["input_snapshot_bytes"]])),
               result_file)
}, error = function(e) {
    writeLines(paste("EMBED_FAIL", conditionMessage(e)), result_file)
    stop(e)
})
