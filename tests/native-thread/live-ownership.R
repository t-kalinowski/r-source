options(threads = 3L, warn = 2)

# The same session environment crosses both boundaries without a proxy.
env <- new.env(parent = emptyenv())
env$count <- 17L
echo <- function(x) x
stopifnot(identical(wait(background(echo, env)), env),
          identical(wait(background(echo, quote(missing_name))), quote(missing_name)),
          identical(wait(background(echo, quote(stop()))), quote(stop())))

# The caller evaluates arguments once, including unused arguments. Defaults
# and promises made within the invocation keep their usual lazy semantics.
calls <- 0L
defaults <- function(x, extra = x + 1L, ignored) {
    inner <- function(a, b) a
    inner(extra, stop("not forced"))
}
f <- background(defaults, ignored = { calls <<- calls + 1L }, x = 9L)
stopifnot(calls == 1L, identical(wait(f), 10L))

# A promise inside shared dots belongs to the enclosing interpreter.
# An unsuccessful worker read must leave it forceable by the caller.
for (factory in list(function(...) function() list(...),
                     function(...) function() ..1)) {
    touched <- FALSE
    read <- factory({ touched <<- TRUE; 42L })
    problem <- tryCatch(wait(background(read)), thread_error = identity)
    stopifnot(inherits(problem, "thread_error"), !touched)
    expected <- read()
    stopifnot(touched, grepl("shared promise", conditionMessage(problem), fixed = TRUE),
              identical(wait(background(read)), expected))
}

# A closure produced on the worker retains its private frame. Repeated wait
# returns the very same frame, and the frame outlives the future.
counter <- function(value) {
    increment <- function() {
        value <<- value + 1L
        value
    }
    increment()
    increment
}
f <- background(counter, 10L)
next_value <- wait(f)
invisible(gc())
stopifnot(next_value() == 12L, wait(f)() == 13L)
rm(f)
invisible(gc())
stopifnot(next_value() == 14L)

modify <- function(x) {
    x[1L] <- 7
    x
}
x <- rep(1.5, 2^18)
jobs <- lapply(1:3, function(i) background(modify, x))
invisible(gc())
out <- lapply(jobs, wait)
rm(jobs)
invisible(gc())
stopifnot(x[1L] == 1.5, all(vapply(out, identical, FALSE, modify(x))))

# A replacement may discard its input, including a child reached by
# a getter. A setter that writes to that same child must still copy.
`replace_all<-` <- function(x, value) value
original <- list(payload = x)
discard <- function() {
    replace_all(original$payload) <- 42
    original
}
job <- background(discard)
stopifnot(identical(wait(job), list(payload = 42)),
          thread_info(job)[["peak_heap_bytes"]] < 8 * length(x))
edit <- function(z) {
    saved <- z
    update <- function() z$payload[1L] <<- 42
    update()
    list(z$payload[1L], saved$payload[1L])
}
for (fun in list(edit, compiler::cmpfun(edit)))
    stopifnot(identical(wait(background(fun, original)), list(42, 1.5)),
              original$payload[1L] == 1.5)

# Writes through a free name and through an explicit environment both fail.
change_global <- function() x <<- 9L
change_field <- function(e) e$count <- 0L
for (job in list(background(change_global), background(change_field, env))) {
    message <- tryCatch(wait(job), thread_error = conditionMessage)
    stopifnot(grepl("shared environment", message, fixed = TRUE))
}
stopifnot(x[1L] == 1.5, env$count == 17L)

# Allocate and discard many times the worker nursery. Keep a captured
# value and a local binding live over each local collection.
compute <- function(x, n) {
    total <- 0
    for (i in seq_len(n)) total <- total + (x[[1L]] * i)
    list(x, total)
}
jobs <- lapply(1:3, function(i) background(compute, x, 50000L))
while (!all(vapply(jobs, resolved, FALSE))) invisible(gc())
stopifnot(all(vapply(lapply(jobs, wait), identical, FALSE, compute(x, 50000L))))
for (job in jobs) {
    info <- thread_info(job)
    stopifnot(info[["collections"]] > 0, info[["collection_seconds"]] > 0)
}
cat("Shared identity, private mutation, local GC and result lifetime passed\n")
