native_make <- function(n) .Call(C_native_make, as.integer(n))
native_apply <- function(f, x) .Call(C_native_apply, f, x)
native_error <- function() .Call(C_native_error)
native_worker <- function(x) .Call(C_native_worker, x)
