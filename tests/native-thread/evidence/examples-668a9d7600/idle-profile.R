# Use the test fixture installed by stock R, see README.md.
library(threadpolicy)
options(threads = 1L, threads.direct = TRUE, warn = 2L)
invisible(compiler::enableJIT(0L))
weight <- 2
calculate <- function(n) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    total
}
fd <- thread_event_fd()
measure <- function(caller, iteration) {
    thread_poll()
    job <- NULL
    t <- as.numeric(Sys.time())
    if (caller == "host") {
        native_idle(fd, function() {
            job <<- background(calculate, 4096L)
            thread_poll()
            job
        }, function() {
            thread_poll()
            resolved(job)
        })
    } else {
        job <- background(calculate, 4096L)
        if (caller == "select") while (!resolved(job)) Sys.sleep(0.001)
        if (caller == "poll") while (!resolved(job)) thread_poll()
    }
    value <- wait(job)
    ms <- 1000 * (as.numeric(Sys.time()) - t)
    info <- thread_info(job)
    stopifnot(identical(value, 8192))
    data.frame(iteration, caller, ms, lookups = info[["lookups"]],
               requests = info[["requests"]], session_requests = info[["session_requests"]])
}
callers <- c("wait", "host", "select", "poll")
invisible(lapply(callers, measure, 0L))
out <- lapply(1:7, function(i) {
    order <- if (i %% 2L) callers else rev(callers)
    do.call(rbind, lapply(order, measure, i))
})
write.csv(do.call(rbind, out), row.names = FALSE)
