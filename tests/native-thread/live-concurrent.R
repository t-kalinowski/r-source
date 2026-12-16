# Also run this script under Memcheck and Helgrind. Exercise shared reads,
# duplicate-on-write and the same primitive with named arguments in several
# interpreters, then reuse each slot after its allocation pages have gone.
options(warn = 2, threads = 3L)

# A worker may still be evaluating BODY(f). The session can call the
# same closure, but its JIT must not replace that body while it is lent.
old <- compiler::enableJIT(3L)
compiled <- function(fun) {
    tryCatch({
        invisible(capture.output(compiler::disassemble(fun)))
        TRUE
    }, error = function(e) FALSE)
}
f <- function(run) {
    if (run) repeat {}
    total <- 0
    for (i in seq_len(10L)) total <- total + i
    total
}
reader <- background(f, TRUE)
while (thread_info(reader)[["lookups"]] == 0 && !resolved(reader)) thread_poll()
stopifnot(!compiled(f), identical(f(FALSE), 55), identical(f(FALSE), 55),
          !compiled(f), cancel(reader))
stopifnot(inherits(tryCatch(wait(reader), error = identity), "thread_cancelled"),
          identical(f(FALSE), 55), identical(f(FALSE), 55), compiled(f))
invisible(compiler::enableJIT(old))

input <- rep(2.5, 128L)
work <- function(x, n) {
    z <- 1
    increment <- function() z <<- z + 1
    for (i in seq_len(n)) {
        increment()
        x[1L] <- x[1L] + 1
    }
    list(x, z, input, log(base = 2, x = 8))
}
for (i in seq_len(6L)) {
    jobs <- lapply(1:3, function(k) background(work, input, 30L))
    expected <- work(input, 30L)
    invisible(gc())
    for (job in jobs) stopifnot(identical(wait(job), expected))
}
rm(jobs, job)
invisible(gc())
thread_poll()
stopifnot(thread_info()$pending == 0L)
unused <- function(x) x
jobs <- lapply(1:3, function(i) background(unused, 1L, extra = i))
for (job in jobs) {
    message <- tryCatch(wait(job), thread_error = conditionMessage)
    stopifnot(grepl("unused argument", message, fixed = TRUE))
}
cat("Concurrent calls with shared inputs and private assignment passed\n")
