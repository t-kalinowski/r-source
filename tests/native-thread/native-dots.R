options(threads = 2L, warn = 2)
library(threadpolicy)
field <- getDLLRegisteredRoutines("threadpolicy")$.Call$native_dot_field
options(threads.native = list(field))

# Inspecting dots must not force the promise. The session can force it
# while a worker is inspecting its type. Refer back to the same frame.
metadata <- function(env) {
    list(.Call(field, env, 0L), .Call(field, env, 1L), .Call(field, env, 2L))
}
observe <- function(env, gate) {
    gate$ready <- TRUE
    while (.Call(field, env, 0L) == 2L) {}
    .Call(field, env, 3L)
}
inspect <- function(...) {
    env <- environment()
    gate <- new.env(parent = emptyenv())
    before <- metadata(env)
    job <- background(metadata, env)
    stopifnot(identical(wait(job), before), thread_info(job)[["exclusive"]] == 0,
              identical(before, list(2L, quote(x + 1L), globalenv())))
    job <- background(observe, env, gate)
    while (!isTRUE(gate$ready)) {}
    stopifnot(identical(..1, 42L), identical(wait(job), before[[2L]]),
              thread_info(job)[["exclusive"]] == 0)
    after <- function(env) .Call(field, env, 3L)
    stopifnot(identical(mtlapply(list(env, env), after), rep(before[2L], 2L)))
}
x <- 41L
inspect(x + 1L)
compiler::cmpfun(inspect)(x + 1L)
cat("Stock DLL reads of shared dots before and after forcing passed\n")
