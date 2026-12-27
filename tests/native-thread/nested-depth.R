options(threads = 1L, warn = 2L)
invisible(compiler::enableJIT(0L))

# Each unfinished wait retains a distinct execution stack.
recurse <- function(n) {
    if (n == 0L) return(42L)
    wait(background(recurse, n - 1L))
}

# Each continuation starts after its predecessor has returned. Only
# the leaf remains in the caller's frame and only one wait stays active.
chain <- function(n) {
    last <- background(0L)
    for (i in seq_len(n)) last <- then(last, `+`, 1L)
    wait(last)
}

for (compiled in c(FALSE, TRUE)) {
    if (compiled) {
        recurse <- compiler::cmpfun(recurse)
        chain <- compiler::cmpfun(chain)
    }
    job <- background(recurse, 4096L)
    stopifnot(identical(wait(job), 42L),
              identical(wait(background(recurse, 2L)), 42L),
              identical(wait(background(chain, 4096L)), 4096L))
    rm(job)
    invisible(gc())
    thread_poll()
    stopifnot(thread_info()$pending == 0L, thread_info()$live_tasks == 0L)
}

cat("Deep independent waits and continuation chains released all jobs\n")
