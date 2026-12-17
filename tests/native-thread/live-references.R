options(threads.direct = TRUE, threads = 2L, warn = 2)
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
cat("Reference object headers, frame growth and enumeration passed\n")
