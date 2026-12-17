native_mutate <- function(x, value) .Call(C_native_mutate, x, as.double(value))
native_replace_strings <- function(x) .Call(C_native_replace_strings, x)
native_clear_first <- function(x) invisible(.Call(C_native_clear_first, x))
native_materialized <- function(x) .Call(C_native_materialized, x)
native_callback <- function(f) .Call(C_native_callback, f)
native_readable <- function(fd) .Call(C_native_readable, fd)
native_on_poll <- function(x, f) .Call(C_native_on_poll, x, f)
native_idle <- function(fd, submit, ready = NULL, collect = FALSE)
    .Call(C_native_idle, fd, submit, ready, collect)
native_lazy_list <- function(n, fun) .Call(C_native_lazy_list, as.integer(n), fun)
native_lazy_strings <- function(n, fun) .Call(C_native_lazy_strings, as.integer(n), fun)
native_lazy_raw <- function(n, fun) .Call(C_native_lazy_raw, as.integer(n), fun)
native_custom_vector <- function(n = 4096L, failure = c("none", "null", "error")) {
    failure <- match.arg(failure)
    mode <- match(failure, c("none", "null", "error")) - 1L
    .Call(C_native_custom_vector, as.integer(n), as.integer(mode))
}
native_custom_connection <- function() .Call(C_native_custom_connection)
native_custom_stats <- function() .Call(C_native_custom_stats)
