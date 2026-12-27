# Compile ownership.c once with stock R. Use that same DLL in every build.
args <- commandArgs(trailingOnly = TRUE)
stopifnot(length(args) == 3L, args[1L] %in% c("session", "worker"))
n <- as.integer(args[2L])
samples <- as.integer(args[3L])
stopifnot(n > 0L, n %% 2L == 0L, samples > 0L)
options(threads = 1L, warn = 2L)
invisible(compiler::enableJIT(0L))
dll <- dyn.load("ownership.so")
measure <- getDLLRegisteredRoutines(dll)$.Call$measure
input <- list(1L, 2L)
work <- function() .Call(measure, n, input)
run <- function(i) {
    invisible(gc())
    if (args[1L] == "worker") {
        job <- background(work)
        cpu <- wait(job)
        info <- thread_info(job)
        stopifnot(info[["native_calls"]] == 1, info[["exclusive"]] == 0,
                  info[["promoted"]] == 0, info[["host_calls"]] == 0,
                  info[["collections"]] == 0)
    } else cpu <- work()
    stopifnot(length(cpu) == 6L, all(is.finite(cpu)), all(cpu > 0),
              identical(input, list(1L, 2L)))
    data.frame(mode = args[1L], sample = i,
               operation = c("integer_read", "list_read", "input_read",
                             "integer_write", "list_write", "allocate"),
               count = c(rep(n, 5L), 4096L), cpu_ns = cpu)
}
invisible(run(0L))
write.csv(do.call(rbind, lapply(seq_len(samples), run)), row.names = FALSE)
