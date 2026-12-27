# Measure operations on one completed future in forward or reverse order.
args <- commandArgs(TRUE)
n <- as.integer(args[[1L]])
reverse <- as.integer(args[[2L]])
stopifnot(length(args) == 2L, n > 0L, reverse %in% 0:1)
options(threads = 2L, warn = 2L)
invisible(compiler::enableJIT(0L))
f <- background(42L)
stopifnot(identical(wait(f), 42L))
direct <- compiler::cmpfun(function(future) TRUE)
functions <- list(direct = direct, cancel = cancel, resolved = resolved,
                  status = thread_status, wait = wait, wait_any = wait_any)
answers <- list(direct = TRUE, cancel = FALSE, resolved = TRUE,
                status = "succeeded", wait = 42L, wait_any = 1)
work <- compiler::cmpfun(function(fn, input, n) {
    for (i in seq_len(n)) value <- fn(input)
    value
})
sample <- function(name) {
    fn <- functions[[name]]
    input <- if (name == "wait_any") list(f) else f
    expected <- answers[[name]]
    stopifnot(identical(work(fn, input, 32L), expected))
    invisible(gc())
    thread_poll()
    cat("START ", name, "\n", sep = "", file = stderr())
    cpu <- proc.time()
    start <- Sys.time()
    result <- work(fn, input, n)
    finish <- Sys.time()
    cpu <- proc.time() - cpu
    cat("STOP ", name, "\n", sep = "", file = stderr())
    stopifnot(identical(result, expected), identical(wait(f), 42L),
              thread_info()$pending == 0)
    elapsed <- as.double(finish) - as.double(start)
    data.frame(workload = name, calls = n, elapsed_ms = 1e3 * elapsed,
               us_per_call = 1e6 * elapsed / n, cpu_ms = 1e3 * sum(cpu[1:2]))
}
order <- names(functions)
if (reverse) order <- rev(order)
write.csv(do.call(rbind, lapply(order, sample)), row.names = FALSE)
