options(threads = 1L, warn = 2L)
delayedAssign("trigger", 42L)
build <- compiler::cmpfun(function(n) {
    x <- NULL
    for (i in seq_len(n)) x <- list(x)
    report <- tryCatch(trigger, error = conditionMessage)
    stopifnot(grepl("mem.maxNSize()", report, fixed = TRUE), length(x) == 1L)
    x <- NULL
    trigger
})
stopifnot(identical(wait(background(1L)), 1L))
limit <- gc()["Ncells", "gc trigger"]
stopifnot(mem.maxNSize(limit) == limit)
before <- thread_info()$exclusive_jobs
job <- background(build, as.integer(limit + 10000L))
stopifnot(identical(wait(job), 42L), thread_info()$exclusive_jobs == before + 1,
          gc()["Ncells", "gc trigger"] <= limit,
          identical(wait(background(42L)), 42L))
cat("PASS nodes\n")
