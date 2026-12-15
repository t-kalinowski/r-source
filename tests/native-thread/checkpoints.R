options(threads = 3L, warn = 2)
library(nativecompat)
library(threadpolicy)
invisible(native_ready)

# The worker needs the main interpreter to call native code before it
# can leave the loop. The value must stay at its submission-time version.
read <- function(x, fd) {
    first <- sum(x)
    while (!native_ready(fd)) {
        if (x[[1L]] != 2) stop("observed native write")
    }
    gc()
    list(first, sum(x), x)
}
compiled <- compiler::cmpfun(read)
for (fn in list(read, compiled)) {
    gate <- background(repeat {})
    fd <- thread_event_fd(gate)
    x <- rep(2, 100000L)
    reader <- background(fn(x, fd))
    while (thread_status(reader) == "queued") {}
    before <- thread_info()
    # The compiled function can also borrow its instruction location table.
    shared <- thread_info(reader)[["input_shared_bytes"]]
    stopifnot(thread_status(reader) == "running",
              shared == before$pinned_bytes, shared >= 8 * length(x))
    native_mutate(x, 9)
    stopifnot(!resolved(reader), x[[1L]] == 9, cancel(gate),
              identical(wait(reader), list(200000, 200000, rep(2, 100000L))),
              thread_info(reader)[["worker_copy_bytes"]] == 0,
              thread_info()$detached_bytes - before$detached_bytes == shared)
}

# A forwarded character directory and a direct atomic input can refer to
# the main heap through different edges of the same running job.
text <- sprintf("row-%05d", 1:10000)
parent <- background(text)
stopifnot(identical(wait(parent), text))
x <- rep(2, 100000L)
gate <- background(repeat {})
fd <- thread_event_fd(gate)
reader <- background({
    keys <- wait(parent)
    while (!native_ready(fd)) {
        if (keys[5] != "row-00005" || x[1] != 2) stop("observed native write")
    }
    list(keys, x)
})
while (thread_status(reader) == "queued") {}
native_replace_strings(text)
native_mutate(x, 19)
invisible(gc())
stopifnot(!resolved(reader), cancel(gate),
          identical(wait(reader), list(sprintf("row-%05d", 1:10000), rep(2, 100000L))),
          all(text == "replacement"), x[1] == 19)
cat("Native writes detach active readers at evaluator checkpoints\n")
