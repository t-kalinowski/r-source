options(threads = 3L, warn = 2)
library(nativecompat)
# All three wrappers and their DLL were installed with pristine R.
stopifnot(identical(native_apply(identity, 3L), 3L))
invisible(native_error)
invisible(native_make)
invisible(native_worker)
invisible(native_pointer)
invisible(native_trycatch)
invisible(native_calling_handler)
x <- rep(1.5, 10000L)
callback <- function(x) {
    gc()
    x + 1
}
call <- function(x) nativecompat::native_apply(callback, x)
for (f in list(call, compiler::cmpfun(call))) {
    stopifnot(identical(wait(background(f(x))), x + 1))
}
# The worker routine allocates through R's C API and reports whether it
# is running in the original or an independent copy of the shared library.
stopifnot(identical(native_worker(x), list(TRUE, sum(x))))
jobs <- lapply(1:12, function(i) background(native_worker(x)))
for (job in jobs)
    stopifnot(identical(wait(job), list(FALSE, sum(x))),
              thread_info(job)[["worker_copy_bytes"]] == 0)
failure <- tryCatch(wait(background(native_error())), error = identity)
stopifnot(inherits(failure, "thread_error"),
          identical(conditionMessage(failure), "native expected condition"))
stopifnot(identical(wait(background(native_trycatch(identity, 7L))), 7L),
          identical(wait(background(native_trycatch(function(x) stop("x"), 7L))),
                    "caught"))
stopifnot(isTRUE(native_calling_handler()),
          isTRUE(wait(background(native_calling_handler()))))

# An R expression cannot use an arbitrary external pointer as a callback
# record for the internal bridge used by the C tryCatch API.
invalid_callback <- tryCatch(
    wait(background(.Internal(C_tryCatchHelper(native_pointer(), 0L, NULL)))),
    error = identity)
stopifnot(inherits(invalid_callback, "thread_error"),
          grepl("unsupported", conditionMessage(invalid_callback)))

# An ordinary registration in the same DLL does not authorize worker use.
unsafe <- tryCatch(background(native_make(5L)), error = identity)
stopifnot(inherits(unsafe, "error"), grepl("external pointer", conditionMessage(unsafe)))
symbol <- getDLLRegisteredRoutines("nativecompat")$.Call$native_apply
stopifnot(identical(wait(background(.Call(symbol, identity, 123L))), 123L))
wrong <- function() .Call(symbol, 1L)
for (fun in list(wrong, compiler::cmpfun(wrong)))
    stopifnot(inherits(try(wait(background(fun())), silent = TRUE), "try-error"))
stopifnot(inherits(try(wait(background(.Call("native_worker", x))), silent = TRUE), "try-error"),
          identical(wait(background(1L)), 1L))
cat("Stock-built opt-in native routines and worker-local R API passed\n")
