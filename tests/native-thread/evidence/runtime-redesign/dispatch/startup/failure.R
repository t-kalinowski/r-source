# Rscript --vanilla --max-connections=1200 descriptors.R
# Linux with more than 1030 available descriptors. glibc select() takes
# descriptors below FD_SETSIZE (1024), including the pool's read end.
options(threads = 2L, warn = 2L)
pipes <- function() {
    paths <- list.files("/proc/self/fd", full.names = TRUE)
    sort(grep("^pipe:", Sys.readlink(paths), value = TRUE))
}
full <- lapply(seq_len(1024L), function(i) file("/dev/null", "rb"))
before <- pipes()
rejected <- function(x) {
    msg <- tryCatch(x, error = conditionMessage)
    stopifnot(identical(msg, "file descriptor is too large for select()"),
              thread_info()$workers == 0L)
    pipes()
}
first <- rejected(thread_event_fd())
second <- rejected(background(42L))
invisible(lapply(full, close))
cat("Pipe ends before and after rejected submissions:",
    length(before), length(first), length(second), "\n")
fd <- thread_event_fd()
pool <- Sys.readlink(file.path("/proc/self/fd", fd))
stopifnot(startsWith(pool, "pipe:"), identical(thread_event_fd(), fd),
          identical(wait(background(42L)), 42L),
          identical(mtlapply(1:2, identity), as.list(1:2)),
          thread_info()$pending == 0L)
stopifnot(identical(first, before), identical(second, before),
          identical(pipes(), sort(c(before, pool, pool))))
cat("Failed pool starts left no pipes and a later submission succeeded\n")
