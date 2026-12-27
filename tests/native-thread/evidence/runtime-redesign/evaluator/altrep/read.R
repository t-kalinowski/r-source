args <- commandArgs(TRUE)
stopifnot(length(args) == 2L, args[[1L]] %in% c("control", "direct"))
stage <- args[[1L]]
width <- as.integer(args[[2L]])
stopifnot(width %in% c(0L, 2L, 5L))
options(threads = max(1L, width), warn = 2)
invisible(compiler::enableJIT(0L))
iterate <- if (width) mtlapply else lapply
n <- 131072L
values <- list(integer = seq_len(n), real = as.double(seq_len(n)),
               wrapped = structure(seq_len(n), label = "index"),
               flat = seq_len(n) + 0L)
scan <- compiler::cmpfun(function(x) {
    ans <- 0
    for (i in seq_along(x)) ans <- ans + x[[i]]
    ans
})
increment <- compiler::cmpfun(function(i) i + 1L)
trial <- function(kind) {
    if (kind == "map") {
        x <- 1:200
        f <- increment
        expected <- as.list(2:201)
        count <- 500L
    } else {
        x <- rep(list(values[[kind]]), 10L)
        f <- scan
        expected <- rep(list(n * (n + 1) / 2), 10L)
        count <- 2L
    }
    set.seed(23L)
    if (width) invisible(runif(6L * (count + 1L)))
    seed <- .Random.seed
    set.seed(23L)
    stopifnot(identical(iterate(x, f), expected))
    invisible(gc())
    before <- thread_info()
    start_cpu <- proc.time()
    start <- Sys.time()
    for (i in seq_len(count)) ans <- iterate(x, f)
    elapsed <- as.double(Sys.time()) - as.double(start)
    cpu <- proc.time() - start_cpu
    after <- thread_info()
    stopifnot(identical(ans, expected), identical(.Random.seed, seed))
    data.frame(stage, width, kind, count, elapsed_ms = elapsed * 1e3,
               cpu_ms = sum(cpu[1:2]) * 1e3,
               requests = after$requests - before$requests,
               host_calls = after$host_calls - before$host_calls,
               promoted = after$promoted_jobs - before$promoted_jobs)
}
out <- lapply(c(names(values), "map"), trial)
out <- do.call(rbind, out)
stopifnot(all(out$host_calls == 0), all(out$promoted == 0))
write.csv(out, row.names = FALSE, quote = FALSE)
