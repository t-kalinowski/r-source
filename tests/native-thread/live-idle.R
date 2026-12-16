library(threadpolicy)
options(threads = 1L, warn = 2)

# Submit inside the same native frame that will sleep. The worker has
# no chance to ask for 'value' before that frame begins its idle section.
fd <- thread_event_fd()
thread_poll()
value <- 42L
read <- function() value
job <- native_idle(fd, function() {
    f <- background(read)
    stopifnot(thread_status(f) == "queued")
    f
})
thread_poll()
stopifnot(identical(wait(job), 42L), thread_info(job)[["lookups"]] > 0)

# Every transfer passes through the host's native wait. Looking up a
# function once must suffice across trips to this loop.
calculate <- function(n, weight) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    total
}
control <- background(calculate, 4096L, 2)
stopifnot(identical(wait(control), 8192))
hosted <- native_idle(fd, function() job <<- background(calculate, 4096L, 2),
                      function() {
                          thread_poll()
                          resolved(job)
                      })
stopifnot(identical(wait(hosted), 8192),
          thread_info(hosted)[["lookups"]] == thread_info(control)[["lookups"]])

# No native caller may give up an outer scope's writable pointers.
job <- NULL
problem <- tryCatch(native_callback(function() {
    native_idle(fd, function() job <<- background(read))
}), error = identity)
stopifnot(inherits(problem, "error"),
          grepl("enclosing native scope", conditionMessage(problem), fixed = TRUE),
          identical(wait(job), 42L))
cat("Idle host wait releases readers only in the outer native scope\n")
