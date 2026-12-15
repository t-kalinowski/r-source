options(threads = 2L, warn = 2)
# The closure actually executing on a worker must reflect the caller's JIT.
probe <- function(n) {
    value <- 0
    for (i in seq_len(n)) value <- value + i
    sys.function()
}
compiled <- function(fun) {
    tryCatch({
        invisible(capture.output(compiler::disassemble(fun)))
        TRUE
    }, error = function(e) FALSE)
}
old <- compiler::enableJIT(0L)
loop_job <- function() background({
    total <- 0
    for (i in 1:5) total <- total + i
    function() total
})
uncompiled_result <- wait(loop_job())
stopifnot(!compiled(uncompiled_result), identical(uncompiled_result(), 15))
stopifnot(!compiled(wait(background(probe(10L)))))
stopifnot(!any(vapply(mtlapply(1:3, probe), compiled, FALSE)))
invisible(compiler::enableJIT(3L))
compiled_result <- wait(loop_job())
stopifnot(compiled(compiled_result), identical(compiled_result(), 15))
direct <- function(n) {
    value <- 0
    for (i in seq_len(n)) value <- value + i
    sys.function()
}
stopifnot(!compiled(direct), compiled(wait(background(direct(10L)))))
stopifnot(all(vapply(mtlapply(1:3, probe), compiled, FALSE)))

# Preparing the function must not evaluate user code on the caller.
forced <- FALSE
delayedAssign("delayed", {
    forced <- TRUE
    9L
})
lazy <- function(i) {
    for (j in seq_len(i)) i <- i + 1L
    if (i < 0L) delayed else i
}
stopifnot(identical(mtlapply(1:2, lazy), list(2L, 4L)), !forced)
later <- function(i) {
    for (j in seq_len(i)) i <- i + 1L
    if (i < 0L) delayed else i
}
stopifnot(identical(wait(background(later(2L))), 4L), !forced)
delayedAssign("delayed_fun", {
    forced <<- TRUE
    identity
})
stopifnot(identical(wait(background(if (FALSE) delayed_fun(42L) else 4L)), 4L),
          !forced)
makeActiveBinding("active", function() {
    forced <<- TRUE
    1L
}, globalenv())
read_active <- function(i) {
    for (j in seq_len(i)) i <- i + 1L
    active + i
}
error <- tryCatch(mtlapply(1:2, read_active), error = conditionMessage)
stopifnot(grepl("active binding", error), !forced)
error <- tryCatch(background(read_active(1L)), error = conditionMessage)
stopifnot(grepl("active binding", error), !forced)
invisible(compiler::enableJIT(old))
cat("Cold closures in background jobs and maps respect JIT and lazy bindings\n")
