# Run with --max-ppsize. The fixture uses the installed PROTECT
# interface and keeps its entries live across an R callback.
options(threads = 1L, warn = 2)
library(nativecompat)
arg <- grep("^--max-ppsize=", commandArgs(), value = TRUE)
stopifnot(length(arg) == 1L)
limit <- as.integer(sub("^--max-ppsize=", "", arg))
fit <- (limit %/% 3L) * 2L
protect <- getDLLRegisteredRoutines("nativecompat")$.Call$native_protect
use <- function(n) .Call(protect, n, function() 42L)
overflow <- function(expr) tryCatch(expr, protectStackOverflowError = identity)
expected <- overflow(use(limit))
stopifnot(inherits(expected, "protectStackOverflowError"),
          identical(wait(background(overflow(use(limit)))), expected),
          identical(wait(background(use, fit)), 42L))

# The child and caller fit separately. Together they exceed the limit.
# Recover twice and keep a bytecode operand live across a successful wait.
join <- function() .Call(protect, limit %/% 2L, function() {
    x <- rep.int(19L, 8192L)
    first <- overflow(wait(background(use, fit)))
    second <- overflow(wait(background(use, limit %/% 2L)))
    y <- x[[1L]] + wait(background(use, limit %/% 3L))
    invisible(gc())
    list(first, second, y, x)
})
for (f in list(join, compiler::cmpfun(join))) {
    job <- background(f)
    result <- wait(job)
    stopifnot(inherits(result[[1L]], "protectStackOverflowError"),
              inherits(result[[1L]], "thread_error"),
              identical(result[[1L]], result[[2L]]),
              identical(result[[3L]], 61L),
              identical(result[[4L]], rep.int(19L, 8192L)),
              thread_info(job)[["exclusive"]] == 0,
              identical(wait(background(use, fit)), 42L))
}
cat("Worker protection limits and nested stack overflow recovery passed\n")
