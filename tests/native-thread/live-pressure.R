options(threads = 2L, warn = 2L)

# Keep one worker occupied while the other parks every map input.
# A lazy argument gives the caller a checkpoint after all inputs park.
gate <- new.env(parent = emptyenv())
gate$count <- 0L
producer <- background({
    gate$active <- TRUE
    while (is.null(gate$release)) {}
    TRUE
})
while (is.null(gate$active)) thread_poll()

n <- 128L
item <- function(i, start) {
    if (i == n + 1L) {
        force(start)
        return(i)
    }
    gate$count <- gate$count + 1L
    wait(producer)
    temporary <- numeric(262144L)
    temporary[[1L]] <- i
    sum(temporary)
}
answers <- mtlapply(seq_len(n + 1L), item, start = {
    stopifnot(gate$count == n, !resolved(producer))
    report <- gc(reset = TRUE)
    gate$trigger <- report["Vcells", "gc trigger"]
    gate$collections <- thread_info()$joint_collections
    gate$release <- TRUE
    TRUE
})
collections <- thread_info()$joint_collections
peak <- gc()["Vcells", "max used"]
stopifnot(identical(answers[seq_len(n)], as.list(as.double(seq_len(n)))),
          identical(answers[[n + 1L]], n + 1L), identical(wait(producer), TRUE),
          peak < 3 * gate$trigger,
          collections > gate$collections)
cat("Completed private allocations request collection before the map ends\n")
