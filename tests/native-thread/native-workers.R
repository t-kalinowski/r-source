options(threads = 3L, warn = 2)
library(nativecompat)
reg <- getDLLRegisteredRoutines("nativecompat")$.Call

# Exercise first use from a worker, before any of these helpers run on
# the host. The callback and the C catch must keep the caller's stack.
handlers <- function(i) {
    fail <- quote(stop("caught by R_tryEvalSilent"))
    list(native_trycatch(function(x) { gc(); x + i }, 1L),
         native_trycatch(function(x) stop("caught in C"), i),
         native_calling_handler(),
         .Call(reg$native_tryeval, fail, environment(), TRUE),
         .Call(reg$native_tryeval, quote(2L * i), environment(), FALSE))
}
options(threads.native = list(reg$native_trycatch, reg$native_calling_handler,
                              reg$native_tryeval))
job <- background(handlers, 2L)
stopifnot(identical(wait(job), list(3L, "caught", TRUE, NULL, 4L)),
          thread_info(job)[["exclusive"]] == 0)
before <- thread_info()$exclusive_jobs
stopifnot(identical(mtlapply(1:12, handlers), lapply(1:12, handlers)),
          thread_info()$exclusive_jobs == before)
options(threads.native = "auto")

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
# A package can declare only part of its API concurrent.
ordinary <- background(native_pointer())
stopifnot(typeof(wait(ordinary)) == "externalptr",
          thread_info(ordinary)[["exclusive"]] == 1,
          thread_info(ordinary)[["native_calls"]] == 1)
symbol <- getDLLRegisteredRoutines("nativecompat")$.Call$native_apply
stopifnot(identical(wait(background(.Call(symbol, identity, 123L))), 123L))
wrong <- function() .Call(symbol, 1L)
for (fun in list(wrong, compiler::cmpfun(wrong)))
    stopifnot(inherits(try(wait(background(fun())), silent = TRUE), "try-error"))
stopifnot(inherits(try(wait(background(.Call("native_worker", x))), silent = TRUE), "try-error"),
          identical(wait(background(1L)), 1L))
cat("Stock-built opt-in native routines and worker-local R API passed\n")
