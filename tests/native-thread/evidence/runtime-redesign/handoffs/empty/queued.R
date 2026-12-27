# Reserve the only worker so no other job can finish during submission.
options(threads = 1L, warn = 2L)
invisible(compiler::enableJIT(0L))
n <- 100L
ready <- FALSE
gate <- background({ while (!ready) {} ; TRUE })
while (thread_status(gate) == "queued") thread_poll()
stopifnot(thread_status(gate) == "running")
submit <- compiler::cmpfun(function(x) background(identity, x))
set.seed(71L)
invisible(runif(6L * n))
expected <- .Random.seed
set.seed(71L)
invisible(gc())
thread_poll()
cat("START ", "submit", "\n", sep = "", file = stderr())
jobs <- lapply(seq_len(n), submit)
cat("STOP ", "submit", "\n", sep = "", file = stderr())
stopifnot(identical(expected, .Random.seed),
          identical(vapply(jobs, thread_status, ""), rep("queued", n)))
ready <- TRUE
stopifnot(wait(gate), identical(vapply(jobs, wait, 0L), seq_len(n)),
          thread_info()$pending == 0)
