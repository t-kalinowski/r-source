options(threads = 1L, warn = 2L)
library(threadpolicy)
kind <- commandArgs(TRUE)[[1L]]
set.seed(47L)
expected <- wait(background(runif(1L)))
previous <- .Random.seed
slot <- 42L
delayedAssign("trigger", 1L)
worker <- compiler::cmpfun(function(n, kind) {
    x <- numeric(n)
    message <- switch(kind,
        exclusive = tryCatch(parse(text = "1"), error = conditionMessage),
        host = tryCatch(cat("unexpected call"), error = conditionMessage),
        native = native_callback(function() tryCatch(trigger, error = conditionMessage)),
        unwind = tryCatch(native_callback(function() trigger), error = conditionMessage),
        seed = tryCatch(.Random.seed <<- previous, error = conditionMessage))
    stopifnot(is.character(message), length(message) == 1L,
              grepl("mem.maxVSize()", message, fixed = TRUE), x[[1L]] == 0)
    x <- NULL
    if (kind == "seed") return(runif(1L))
    trigger
})
unit <- 1048576 / 8
limit <- ceiling(gc()["Vcells", "gc trigger"] / unit)
stopifnot(mem.maxVSize(limit) == limit)
set.seed(47L)
job <- background(worker, as.integer((limit + 8) * unit), kind)
answer <- wait(job)
if (kind == "seed") {
    stopifnot(identical(answer, expected), identical(.Random.seed, previous))
} else stopifnot(identical(answer, 1L))
stopifnot(thread_status(job) == "succeeded", identical(wait(background(42L)), 42L),
          gc()["Vcells", "gc trigger"] <= limit * unit)
cat("PASS access-", kind, "\n", sep = "")
