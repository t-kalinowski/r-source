mode <- commandArgs(TRUE)
stopifnot(length(mode) == 1L, mode %in% c("stock", "worker"))
dll <- dyn.load("workeroption.so")
read_option <- getDLLRegisteredRoutines(dll)$.Call$read_option
options(warn = 2L, my.option = 42L)
stopifnot(identical(.Call(read_option, quote(warn)), 2L))
if (mode == "worker") {
    options(threads = 2L, threads.direct = TRUE)
    job <- background({
        options(warn = 1L)
        c(in_R = getOption("warn"), in_C = .Call(read_option, quote(warn)),
          ordinary = .Call(read_option, quote(my.option)))
    })
    answer <- wait(job)
    print(answer)
    stopifnot(identical(answer, c(in_R = 1L, in_C = 1L, ordinary = 42L)),
              thread_info(job)[["native_calls"]] == 2,
              identical(.Call(read_option, quote(warn)), 1L))
}
cat("Session warn =", .Call(read_option, quote(warn)), "\n")
