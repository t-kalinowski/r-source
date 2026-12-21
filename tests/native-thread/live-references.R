options(threads = 2L, warn = 2)
done <- FALSE
inspect <- function(e) {
    reads <- 0L
    while (!done) {
        if (!is.environment(e) || length(e) < 1L || isS4(e)) stop("invalid environment")
        if (!("trigger" %in% ls(envir = e, sorted = FALSE))) stop("lost active name")
        is.object(e)
        reads <- reads + 1L
    }
    reads
}
e <- new.env(hash = TRUE, size = 3L)
called <- FALSE
makeActiveBinding("trigger", function() called <<- TRUE, e)
job <- background(inspect, e)
while (!resolved(job) && thread_info(job)[["lookups"]] < 8) thread_poll()
stopifnot(!resolved(job))
keys <- paste0("key", 1:250)
for (key in keys) {
    e[[key]] <- key
    class(e) <- "watching"
    thread_poll()
    class(e) <- NULL
}
lockEnvironment(e)
done <- TRUE
stopifnot(wait(job) > 0L, !called)

# Enumerating the frame must not read a binding's value.
read_frame <- function(x) list(length(x), names(x), ls(x), attributes(x))
attr(e, "version") <- 1L
stopifnot(identical(wait(background(read_frame, e)), read_frame(e)), !called)

# The caller can keep running during name enumeration, sorting, partial
# attribute matching and reading the complete list of attributes.
metadata <- function(x) {
    list(names(x), ls(x), ls(x, all.names = TRUE, sorted = FALSE),
         attr(x, "vers"), attr(x, "vers", exact = TRUE), attributes(x))
}
for (hash in c(FALSE, TRUE)) {
    frame <- new.env(hash = hash, parent = emptyenv())
    frame$z <- 1L
    frame$.internal <- 2L
    makeActiveBinding("trigger", function() called <<- TRUE, frame)
    attr(frame, "version") <- list(ref = e, data = 1:3)
    attr(frame, "source") <- "test"
    for (fn in list(metadata, compiler::cmpfun(metadata))) {
        expected <- fn(frame)
        stopifnot(identical(wait(background(fn, frame)), expected))
        job <- background(fn, frame)
        while (!resolved(job)) thread_poll()
        stopifnot(identical(wait(job), expected), !called,
                  thread_info(job)[["session_requests"]] == 0)
    }
}
cat("Reference object headers, frame growth and enumeration passed\n")
