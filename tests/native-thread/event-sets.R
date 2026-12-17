library(threadpolicy)
options(threads = 1L, warn = 2)

# Registration while the only worker is busy fixes the order of events.
slow <- background(repeat {})
while (thread_status(slow) == "queued") {}
a <- thread_events()
b <- thread_events()
stopifnot(!native_readable(a$fd), !native_readable(b$fd),
          identical(a$poll(), list()), a$pending() == 0L)
a$add(slow)
b$add(slow, "second loop")
later <- background(10L)
a$add(later, "cancel")
a$add(later, NULL)
stopifnot(a$pending() == 2L, b$pending() == 1L, !native_readable(a$fd))
stopifnot(cancel(later), native_readable(a$fd), !native_readable(b$fd))
thread_poll()
stopifnot(identical(a$poll(), list("cancel", NULL)), !native_readable(a$fd),
          a$pending() == 1L, identical(a$poll(), list()))
stopifnot(cancel(slow))
invisible(try(wait(slow), silent = TRUE))
stopifnot(native_readable(a$fd), native_readable(b$fd),
          identical(a$poll(), list(slow)), !native_readable(a$fd),
          identical(b$poll(), list("second loop")), !native_readable(b$fd))

# A completed future can be watched again. The set holds submitted
# futures alive, even if only the associated data are returned.
count <- function(set) set$pending()
a$add(slow, 3L)
stopifnot(identical(wait(background(count, a)), 1L),
          native_readable(a$fd), identical(a$poll(), list(3L)),
          identical(wait(background(count, a)), 0L))

# Multiple subscribers can watch one completed future. Retain each
# registration in order without copying every previous list of data.
subscribers <- function(n) {
    data <- as.list(seq_len(n))
    data[2:4] <- list(NULL, new.env(), quote(x + 1))
    before <- gc(reset = TRUE)["Vcells", "used"]
    for (i in seq_along(data)) a$add(slow, data[[i]])
    peak <- gc()["Vcells", "max used"] - before
    stopifnot(a$pending() == 1L, native_readable(a$fd),
              identical(a$poll(), data), !native_readable(a$fd),
              a$pending() == 0L)
    peak
}
small <- subscribers(256L)
large <- subscribers(1024L)
stopifnot(large < 8 * small)

many <- lapply(1:256, function(i) background(i))
invisible(lapply(many, wait))
for (i in seq_along(many)) a$add(many[[i]], i)
rm(many)
invisible(gc())
ready <- a$poll()
stopifnot(identical(sort(unlist(ready)), 1:256), !native_readable(a$fd),
          a$pending() == 0L, identical(a$poll(), list()))
failed <- background(stop("failed"))
a$add(failed)
invisible(try(wait(failed), silent = TRUE))
stopifnot(identical(a$poll(), list(failed)))

# A set owns its descriptor. Dropping one never closes a future's
# descriptor or affects a second set.
a$add(failed)
b$add(failed)
fd <- a$fd
rm(a)
invisible(gc())
stopifnot(!file.exists(file.path("/proc/self/fd", fd)),
          native_readable(thread_event_fd(failed)), identical(b$poll(), list(failed)))
cat("Independent event sets, duplicate subscriptions, retention and cleanup passed\n")
