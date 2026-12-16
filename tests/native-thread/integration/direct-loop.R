# A single watcher serves pending binding requests and terminal events.
# The loop can block until either descriptor becomes readable.
library(later)
options(threads = 2L, warn = 2)
loop <- create_loop(parent = NULL)
events <- thread_events()
pool <- thread_event_fd()
answers <- list()
registrations <- 0L
watch <- function() {
    registrations <<- registrations + 1L
    later_fd(function(ready) {
        stopifnot(any(ready))
        thread_poll()
        for (f in events$poll()) answers[[length(answers) + 1L]] <<- wait(f)
        if (events$pending()) watch()
    }, readfds = c(pool, events$fd), loop = loop)
}
calculate <- function(n) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    total
}
weight <- 2
later(function() {
    for (n in 1:4) events$add(background(calculate, n * 4096L))
    watch()
}, loop = loop)
while (length(answers) < 4L)
    stopifnot(run_now(5, loop = loop))
stopifnot(!events$pending(), identical(sort(unlist(answers)), (1:4) * 8192))
stopifnot(registrations < sum(1:4) * 4096L / 8L)
destroy_loop(loop)
cat("Direct jobs finished with", registrations, "watcher registrations\n")
