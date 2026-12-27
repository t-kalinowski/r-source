options(threads = 1L, warn = 2L)
kind <- commandArgs(TRUE)[[1L]]
stopifnot(identical(wait(background(42L)), 42L))
slot <- 42L
delayedAssign("force_marker", 1L)
set.seed(42)
previous <- .Random.seed
worker <- compiler::cmpfun(switch(kind,
    promise = function(n) {
        x <- numeric(n)
        force_marker
        slot <<- x
        TRUE
    },
    seed = function(n) {
        x <- numeric(n)
        .Random.seed <<- previous
        slot <<- x
        TRUE
    },
    caller = function(n) {
        x <- numeric(n)
        force_marker
        x
    }))
cell <- 1048576 / 8
limit <- ceiling(gc()["Vcells", "gc trigger"] / cell)
stopifnot(mem.maxVSize(limit) == limit)
job <- background(worker, as.integer((limit + 8) * cell))
value <- tryCatch(wait(job), error = identity)
stopifnot(identical(slot, 42L), inherits(value, "thread_error"),
          grepl("mem.maxVSize()", conditionMessage(value), fixed = TRUE),
          identical(thread_status(job), "failed"),
          inherits(tryCatch(wait(job), error = identity), "thread_error"),
          identical(wait(background(42L)), 42L),
          gc()["Vcells", "gc trigger"] <= limit * cell)
cat("PASS promote-", kind, "\n", sep = "")
