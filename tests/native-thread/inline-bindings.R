# Bytecode can hold scalars directly in an environment binding. Locking
# such a binding must preserve its value and reject later assignment.
locked <- compiler::cmpfun(function(all) {
    n <- 0L
    for (i in 1:10) n <- n + i
    x <- n / 2
    flag <- n > 1L
    if (all) lockEnvironment(environment(), bindings = TRUE)
    else {
        lockBinding("n", environment())
        lockBinding("x", environment())
        lockBinding("flag", environment())
    }
    list(n, x, flag,
         tryCatch({ n <- 99L; FALSE }, error = function(e) TRUE),
         tryCatch({ x <- 5; FALSE }, error = function(e) TRUE),
         tryCatch({ flag <- FALSE; FALSE }, error = function(e) TRUE),
         n, x, flag)
})
expected <- list(55L, 27.5, TRUE, TRUE, TRUE, TRUE, 55L, 27.5, TRUE)
for (all in c(TRUE, FALSE)) stopifnot(identical(locked(all), expected))
for (all in c(TRUE, FALSE))
    stopifnot(identical(wait(background(locked(all))), expected))

# A closure reading bytecode's inline values should not force the
# submitting interpreter to replace those bindings with boxed values.
read_inline <- compiler::cmpfun(function() {
    total <- 0L
    for (i in 1:10) total <- total + i
    average <- total / i
    positive <- average > 0
    job <- background(list(i, total, average, positive))
    while (!resolved(job)) thread_poll()
    stopifnot(identical(wait(job), list(10L, 55L, 5.5, TRUE)))
    thread_info(job)[["session_requests"]]
})
invisible(read_inline())
read_forced <- compiler::cmpfun(function(i, x, flag) {
    if (flag) x + i
    job <- background(list(i, x, flag))
    stopifnot(identical(wait(job), list(4L, 0.5, TRUE)))
    thread_info(job)[["session_requests"]]
})
forward <- compiler::cmpfun(function(n) read_forced(n + 1L, 1 / 2, n > 2L))
invisible(forward(3L))
stopifnot(read_inline() == 0, forward(3L) == 0)

# Keep the reader in the same loop across changes to the inline
# payloads. Individual reads need not agree about the iteration.
change_inline <- compiler::cmpfun(function() {
    i <- 0L
    x <- 0
    flag <- FALSE
    for (i in 1:2) {
        x <- i / 2
        flag <- i > 1L
    }
    finished <- FALSE
    job <- background({
        while (!finished) {
            n <- i
            d <- x
            if (n < 1L || n > 2048L || d < 0.5 || d > 1024 || is.na(flag))
                stop("invalid inline value")
        }
        list(i, x, flag)
    })
    while (!resolved(job) && thread_info(job)[["lookups"]] < 128L) thread_poll()
    stopifnot(!resolved(job))
    # A for loop first binds its own index to NULL. Keep the published
    # integer in a separate binding throughout the second loop.
    for (k in 1:2048) {
        i <- k + 0L
        x <- i / 2
        flag <- i > 1024L
    }
    finished <- TRUE
    stopifnot(identical(wait(job), list(2048L, 1024, TRUE)),
              thread_info(job)[["session_requests"]] == 0)
})
change_inline()
cat("Locking bytecode scalar bindings passed\n")
