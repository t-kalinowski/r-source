# Let the session wait or repeatedly sum a preallocated numeric vector.
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L)
block <- as.integer(args)
options(threads = 1L, warn = 2)
invisible(compiler::enableJIT(0L))
weight <- 2.5
payload <- rep.int(1.5, 65536L)
local_add <- compiler::cmpfun(function(n, delta) {
    total <- 0
    for (i in seq_len(n)) total <- total + delta
    total
})
free_add <- compiler::cmpfun(function(n, delta) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    total
})
run <- compiler::cmpfun(function(id, active, sample) {
    fun <- if (id == "argument") local_add else free_add
    n <- 2097152L
    invisible(gc())
    before <- thread_info()
    start <- as.numeric(Sys.time())
    job <- background(fun, n, weight)
    if (active) {
        while (!resolved(job)) {
            sum(payload)
        }
    }
    value <- wait(job)
    ms <- 1000 * (as.numeric(Sys.time()) - start)
    after <- thread_info()
    stats <- thread_info(job)
    stopifnot(identical(value, 2.5 * n),
              stats[["bytecode"]] == 1L, after$pending == 0L)
    delta <- function(key) after[[key]] - before[[key]]
    data.frame(block, id, active, sample, ms = round(ms, 6),
               requests = stats[["requests"]], timed = stats[["timed_requests"]],
               session = stats[["session_requests"]], local = stats[["collections"]],
               young = delta("young_collections"), joint = delta("joint_collections"),
               updates = delta("table_updates"))
})
results <- list()
for (i in 0:5) {
    for (id in c("argument", "free")) {
        for (active in if ((block + i) %% 2L) c(FALSE, TRUE) else c(TRUE, FALSE))
            results[[length(results) + 1L]] <- run(id, active, i)
    }
}
write.csv(do.call(rbind, results), row.names = FALSE, quote = FALSE)
