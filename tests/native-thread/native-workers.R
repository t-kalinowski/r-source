options(threads = 3L, warn = 2)
library(nativecompat)
# The DLL was built by stock R and initialized once by the session.
current <- getDLLRegisteredRoutines("nativecompat")$.Call$native_context
in_frame <- function(i) .Call(current, environment())
for (fn in list(in_frame, compiler::cmpfun(in_frame))) {
    stopifnot(fn(1L), wait(background(fn, 1L)),
              identical(mtlapply(1:12, fn), rep(list(TRUE), 12L)))
}
stopifnot(identical(native_apply(identity, 3L), 3L),
          identical(native_trycatch(identity, 7L), 7L),
          identical(native_trycatch(function(x) stop("x"), 7L), "caught"),
          isTRUE(native_calling_handler()))
x <- rep(1.5, 10000L)
callback <- function(x) {
    gc()
    x + 1
}
call <- function(x) nativecompat::native_apply(callback, x)
for (f in list(call, compiler::cmpfun(call))) {
    stopifnot(identical(wait(background(f(x))), x + 1))
}
# Allocation uses worker pages while static data belongs to the loaded DLL.
stopifnot(identical(native_worker(x), list(TRUE, sum(x))))
jobs <- lapply(1:12, function(i) background(native_worker(x)))
for (job in jobs)
    stopifnot(identical(wait(job), list(TRUE, sum(x))),
              thread_info(job)[["native_calls"]] == 1)
failure <- tryCatch(wait(background(native_error())), error = identity)
stopifnot(inherits(failure, "thread_error"),
          identical(conditionMessage(failure), "native expected condition"))
# Registration alone does not authorize a worker to enter a routine.
unsafe <- tryCatch(wait(background(native_pointer())), error = identity)
stopifnot(inherits(unsafe, "thread_error"),
          grepl("registered shared routine", conditionMessage(unsafe), fixed = TRUE))
symbol <- getDLLRegisteredRoutines("nativecompat")$.Call$native_apply
stopifnot(identical(wait(background(.Call(symbol, identity, 123L))), 123L))
wrong <- function() .Call(symbol, 1L)
for (fun in list(wrong, compiler::cmpfun(wrong)))
    stopifnot(inherits(try(wait(background(fun())), silent = TRUE), "try-error"))
stopifnot(inherits(try(wait(background(.Call("native_worker", x))), silent = TRUE), "try-error"),
          identical(wait(background(1L)), 1L))
cat("Stock-built opt-in native routines and worker-local R API passed\n")
