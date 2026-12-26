options(threads = 1L, warn = 2L)
chain <- function(n) {
    last <- background(0L)
    for (i in seq_len(n)) last <- then(last, `+`, 1L)
    wait(last)
}
n <- as.integer(commandArgs(TRUE)[1L])
stopifnot(identical(wait(background(chain, n)), n))
invisible(gc())
thread_poll()
stopifnot(thread_info()$pending == 0L, thread_info()$live_tasks == 0L)
cat("Completed", n, "continuations\n")
