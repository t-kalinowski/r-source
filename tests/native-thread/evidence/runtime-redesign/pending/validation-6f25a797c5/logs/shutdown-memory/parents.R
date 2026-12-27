options(threads = 1L, warn = 2L)
invisible(compiler::enableJIT(0L))
set.seed(1L)
child_first <- function(i, x) wait(background(x)) + i
parent <- function(n) {
    forces <- 0L
    values <- mtlapply(1:2, child_first, x = {
        forces <- forces + 1L
        wait(background(identity, n))
    })
    list(values, forces)
}
gate <- new.env(parent = emptyenv())
blocker <- background({
    gate$open <- TRUE
    while (is.null(gate$done)) {}
    TRUE
})
while (is.null(gate$open) && !resolved(blocker)) thread_poll()
n <- 12L
parents <- lapply(seq_len(n), function(i) background(parent, i))
stopifnot(!resolved(blocker), all(vapply(parents, thread_status, "") == "queued"))
invisible(gc(full = TRUE))
gate$done <- TRUE
stopifnot(wait(blocker))
got <- lapply(parents, wait)
expected <- lapply(seq_len(n), function(i) list(as.list(i + 1:2), 1L))
stopifnot(identical(got, expected), thread_info()$pending == 0L)
rm(blocker, parents, gate, got)
invisible(gc(full = TRUE))
thread_poll()
stopifnot(thread_info()$live_tasks == 0L)
cat("12 queued parents forced one shared argument each\n")
