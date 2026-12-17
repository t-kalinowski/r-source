options(threads = 1L, warn = 2)
invisible(compiler::enableJIT(0L))
output <- commandArgs(TRUE)
stopifnot(length(output) == 1L)

# The first task keeps the sole worker occupied. Later jobs must
# remain queued in submission order until we cancel them.
anchor <- background(identity, 42L)
stopifnot(identical(wait(anchor), 42L))
spin <- background(repeat { resolved(anchor) })
submit <- function(i) background(identity, i)

measure <- function(n, reverse) {
    invisible(gc())
    thread_poll()
    stopifnot(thread_info()$live_tasks == 2L)
    jobs <- lapply(seq_len(n), submit)
    if (reverse) jobs <- rev(jobs)
    stopifnot(thread_status(jobs[[1L]]) == "queued",
              thread_status(jobs[[n]]) == "queued")
    invisible(gc())

    start <- proc.time()
    ok <- vapply(jobs, cancel, FALSE)
    elapsed <- proc.time() - start

    stopifnot(all(ok), thread_info()$pending == 1L,
              thread_status(jobs[[1L]]) == "cancelled",
              thread_status(jobs[[n]]) == "cancelled")
    c(n = n, reverse = as.integer(reverse), elapsed_ms = round(1000 * elapsed[["elapsed"]]),
      cpu_ms = round(1000 * sum(elapsed[1:2])))
}

invisible(measure(100L, FALSE))
samples <- list()
directions <- c(FALSE, TRUE)
for (i in 1:5) {
    for (n in c(1024L, 2048L, 4096L, 8192L)) {
        for (backwards in directions) {
            row <- c(sample = i, measure(n, backwards))
            samples[[length(samples) + 1L]] <- row
        }
    }
    directions <- rev(directions)
}
stopifnot(cancel(spin))
rm(spin, anchor)
invisible(gc())
thread_poll()
stopifnot(thread_info()$live_tasks == 0L)
write.csv(do.call(rbind, samples), output[[1L]], row.names = FALSE)
