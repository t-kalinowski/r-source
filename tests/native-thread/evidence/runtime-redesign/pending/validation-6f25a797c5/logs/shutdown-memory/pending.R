options(threads = 1L, warn = 2L)
invisible(compiler::enableJIT(0L))
set.seed(1L)
gate <- new.env(parent = emptyenv())
job <- background({
    x <- rep.int(19L, 32768L)
    while (is.null(gate$end)) {}
    wait_any(list(gate$end, gate$end))
    x
})
gate$end <- then(job, identity)
while (!resolved(job) && !thread_info(job)[["waiting"]]) thread_poll()
invisible(gc(full = TRUE))
stopifnot(!resolved(job), !resolved(gate$end), thread_info(job)[["waiting"]] == 1,
          thread_info()$pending == 2L)
cat("Exiting with a parked call and a queued continuation\n")
