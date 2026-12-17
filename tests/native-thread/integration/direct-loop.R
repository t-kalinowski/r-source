# A single watcher serves pending binding requests and terminal events.
# The loop can block until either descriptor becomes readable.
library(later)
options(threads = 2L, warn = 2)
loop <- create_loop(parent = NULL)
events <- thread_events()
fds <- c(thread_event_fd(), events$fd)
answers <- list()
registrations <- integer(3L)
batch <- 0L
weight <- 0
submit <- function() {
    batch <<- batch + 1L
    answers <<- list()
    weight <<- batch + 1
    for (n in 1:4) events$add(background(calculate, n * 4096L))
}
watch <- function() {
    registrations[batch] <<- registrations[batch] + 1L
    later_fd(function(ready) {
        stopifnot(any(ready))
        thread_poll()
        for (f in events$poll()) answers[[length(answers) + 1L]] <<- wait(f)
        if (!events$pending()) {
            stopifnot(identical(sort(unlist(answers)), (1:4) * weight * 4096),
                      identical(events$fd, fds[2L]),
                      registrations[batch] < sum(1:4) * 4096L / 8L)
            if (batch == 3L) return()
            submit()
        }
        watch()
    }, readfds = fds, loop = loop)
}
calculate <- function(n) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    total
}
later(function() {
    submit()
    watch()
}, loop = loop)
while (batch < 3L || events$pending())
    stopifnot(run_now(5, loop = loop))
stopifnot(!events$pending(), identical(events$poll(), list()))
destroy_loop(loop)
invisible(gc())
thread_poll()
stopifnot(thread_info()$live_tasks == 0L)
cat("Watcher registrations per batch:", registrations, "\n")
