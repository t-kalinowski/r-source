options(warn = 2L, threads = 2L)
invisible(compiler::enableJIT(0L))
stopifnot(thread_info()$workers == 0L)
set.seed(47L)
invisible(runif(6L))
target <- .Random.seed
set.seed(47L)
start <- Sys.time()
answer <- mtlapply(1:2, identity)
finish <- Sys.time()
stopifnot(identical(answer, list(1L, 2L)), identical(.Random.seed, target),
          thread_info()$workers == 2L, thread_info()$pending == 0L)
cat("first_us=", as.numeric(finish - start, units = "secs") * 1e6, "\n", sep = "")
