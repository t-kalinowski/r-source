# Run after attaching the package in session.R. A common gate establishes
# distinct jobs in flight, even for expressions that finish very quickly.
if (width == 1L) {
    jobs <- list(base::background(probe))
} else {
    gate <- new.env(parent = emptyenv())
    gate$open <- FALSE
    run_probe <- function() {
        while (!gate$open) {}
        probe()
    }
    jobs <- lapply(seq_len(width), function(i) base::background(run_probe))
    while (any(vapply(jobs, base::thread_status, "") == "queued"))
        base::thread_poll()
    running <- all(vapply(jobs, base::thread_status, "") == "running")
    gate$open <- TRUE
    stopifnot(running)
}

values <- lapply(jobs, function(job) tryCatch(base::wait(job), thread_error = identity))
info <- do.call(rbind, lapply(jobs, base::thread_info))
errors <- vapply(values, function(x)
    if (inherits(x, "thread_error")) conditionMessage(x) else "", "")
write.csv(data.frame(info[, c("worker", "exclusive", "native_calls", "promoted",
                             "host_calls"), drop = FALSE],
                     error = errors), paste0(output, ".jobs"), row.names = FALSE)
stopifnot(length(unique(info[, "worker"])) == width)
for (i in which(errors == "")) {
    stopifnot(length(values[[i]]) > 0L)
    suffix <- if (width == 1L) "" else paste0(".", i)
    saveRDS(values[[i]], paste0(output, suffix, ".rds"), compress = FALSE)
}
