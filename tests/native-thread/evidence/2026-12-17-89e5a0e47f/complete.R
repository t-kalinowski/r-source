# Compare the same queue sizes when every job runs and returns a result.
options(threads = 1L, warn = 2)
invisible(compiler::enableJIT(0L))
output <- commandArgs(TRUE)
stopifnot(length(output) == 1L)
anchor <- background(identity, 42L)
stopifnot(identical(wait(anchor), 42L))
spin <- function() repeat { resolved(anchor) }
submit <- function(i) background(identity, i)

measure <- function(n) {
    invisible(gc())
    thread_poll()
    stopifnot(thread_info()$live_tasks == 1L)
    blocker <- background(spin)
    jobs <- lapply(seq_len(n), submit)
    stopifnot(thread_status(jobs[[1L]]) == "queued",
              thread_status(jobs[[n]]) == "queued")
    invisible(gc())

    start <- proc.time()
    released <- cancel(blocker)
    values <- lapply(jobs, wait)
    elapsed <- proc.time() - start

    stopifnot(released, identical(values, as.list(seq_len(n))),
              thread_info()$pending == 0L, thread_info()$snapshot_workers == 0L)
    c(n = n, elapsed_ms = round(1000 * elapsed[["elapsed"]]),
      cpu_ms = round(1000 * sum(elapsed[1:2])))
}

invisible(measure(100L))
samples <- list()
for (i in 1:5) {
    for (n in c(1024L, 2048L, 4096L, 8192L)) {
        samples[[length(samples) + 1L]] <- c(sample = i, measure(n))
    }
}
rm(anchor)
invisible(gc())
thread_poll()
stopifnot(thread_info()$live_tasks == 0L)
write.csv(do.call(rbind, samples), output[[1L]], row.names = FALSE)
