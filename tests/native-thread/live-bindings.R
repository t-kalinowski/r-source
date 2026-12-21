# Ordinary bindings keep object identity across worker and session heaps.
options(threads = 4L, warn = 2L)
invisible(compiler::enableJIT(0L))
target <- new.env(parent = emptyenv())

# Each input changes one binding. Readers can walk the frame before
# and after that write without asking the session to do the lookup.
keys <- paste0("key", seq_len(128L))
write_read <- function(key) {
    target[[key]] <- key
    list(target[[key]], exists(key, target, inherits = FALSE), parent.env(target))
}
expected <- lapply(keys, write_read)
stopifnot(identical(mtlapply(keys, write_read), expected))
target <- new.env(parent = emptyenv(), size = 3L)
before <- thread_info()$session_requests
stopifnot(identical(mtlapply(keys, write_read), expected),
          thread_info()$session_requests - before == length(keys),
          length(target) == length(keys))
target <- new.env(parent = emptyenv())

publish <- function(e, key) {
    value <- list(NULL, NA, 1:1000000, c(2L, 3L), 1+2i, as.raw(7L),
                  c(a = "first", b = "second"), quote(x + 1),
                  expression(a, b), pairlist(arg = 3L), sum,
                  structure(matrix(1:6, 2), note = "hello"),
                  data.frame(x = 1:3, y = c(TRUE, FALSE, NA)),
                  rep(3.5, 65536L))
    assign(key, value, envir = e)
    held <- e[[key]]
    value[[14L]][[1L]] <- 7.5
    .GlobalEnv$written <- value
    e[[key]] <- NULL
    e$old <- held
    list(held, exists(key, envir = e, inherits = FALSE), e[[key]], written)
}
for (fn in list(publish, compiler::cmpfun(publish))) {
    expected <- fn(new.env(parent = emptyenv()), "key")
    rm(written)
    job <- background(fn, target, "key")
    actual <- wait(job)
    rm(job)
    invisible(gc())
    stopifnot(identical(actual, expected), identical(target$old, expected[[1L]]),
              identical(written, expected[[4L]]), is.null(target$key),
              exists("key", target, inherits = FALSE))
    target$old[[14L]][1L] <- 42
    stopifnot(actual[[1L]][[14L]][[1L]] == 3.5, written[[14L]][[1L]] == 7.5)
}

# The allocator reserves spare capacity when a vector grows in place.
# Both readers must see its length, not the capacity of its allocation.
grow <- function(e) {
    x <- integer()
    for (i in 1:101) x[i] <- i
    e$numbers <- x
    length(x)
}
stopifnot(identical(wait(background(grow, target)), 101L),
          identical(target$numbers, seq_len(101L)))

# A shared input can be rebound unchanged. An environment created by a
# worker must keep its identity, aliases and cycles after publication.
link <- function(e, object) {
    child <- new.env(parent = emptyenv())
    child$self <- child
    child$ref <- object
    e$pair <- list(child, child)
    child$n <- 42L
    e$also <- child
    child
}
for (fn in list(link, compiler::cmpfun(link))) {
    ref <- new.env()
    child <- wait(background(fn, target, ref))
    invisible(gc())
    stopifnot(identical(target$pair, list(child, child)),
              identical(target$also, child), identical(child$self, child),
              identical(child$ref, ref), identical(child$n, 42L))
}

# Capturing the call frame also publishes the bindings inside it. Changes
# made through the original frame remain visible to the published closure.
capture <- function(e, x) {
    old <- x
    f <- function() x
    e$read <- f
    x <- x + 1L
    list(f, e$read(), old)
}
for (fn in list(capture, compiler::cmpfun(capture))) {
    result <- wait(background(fn, target, 41L))
    invisible(gc())
    stopifnot(identical(target$read, result[[1L]]), identical(result[[2L]], 42L),
              identical(target$read(), 42L), identical(result[[3L]], 41L))
}

# A loop may have saved the old location of its index before an escaping
# closure made the frame shared. Each later iteration updates that binding.
index <- function(e) {
    for (i in 1:5)
        if (i == 2L) e$read <- function() i
    list(i, e$read())
}
for (fn in list(index, compiler::cmpfun(index))) {
    stopifnot(identical(wait(background(fn, target)), list(5L, 5L)),
              identical(target$read(), 5L))
}

# Replacement must also work inside a frame that has already escaped.
revise <- function(e, x) {
    old <- x
    e$first <- function() x
    x[1L] <- x[1L] + 5L
    e$second <- function() x
    list(x, old, e$first(), e$second())
}
for (fn in list(revise, compiler::cmpfun(revise))) {
    expected <- fn(new.env(), 1:3)
    stopifnot(identical(wait(background(fn, target, 1:3)), expected),
              identical(target$first(), expected[[1L]]),
              identical(target$second(), expected[[1L]]))
}

# Publishing a frame can happen inside the evaluation of its own default
# argument. Complete the original promise, or leave it restartable if
# that evaluation is interrupted.
escape <- function(e, x = {
    e$frame <- environment()
    if (action == "error") stop("interrupted default")
    if (action == "wait") repeat {}
    list(answer = rep(42L, 4096L))
}) {
    x
    TRUE
}
for (fn in list(escape, compiler::cmpfun(escape))) {
    for (action in c("finish", "error", "wait")) {
        e <- new.env()
        job <- background(fn, e)
        if (action == "wait") {
            while (!exists("frame", e, inherits = FALSE) && !resolved(job)) thread_poll()
            stopifnot(cancel(job))
        }
        value <- tryCatch(wait(job), error = identity)
        if (action == "finish") stopifnot(isTRUE(value))
        if (action == "error") stopifnot(identical(conditionMessage(value), "interrupted default"))
        if (action == "wait") stopifnot(inherits(value, "thread_cancelled"))
        action <- "finish"
        invisible(gc())
        stopifnot(identical(suppressWarnings(e$frame$x), list(answer = rep(42L, 4096L))))
    }
}

# Replacing a binding must not invoke its earlier value.
called <- FALSE
delayedAssign("late", { called <<- TRUE; 1L }, assign.env = target)
stopifnot(identical(wait(background(target$late <- 4L)), 4L),
          identical(target$late, 4L), !called)
makeActiveBinding("hook", function(value) called <<- TRUE, target)
lockBinding("late", target)
locked <- new.env()
lockEnvironment(locked)
rejected <- function(f) inherits(tryCatch(wait(f), error = identity), "thread_error")
stopifnot(rejected(background(target$hook <- list(1L))),
          rejected(background(target$late <- NULL)),
          rejected(background(locked$new <- TRUE)),
          rejected(background(assign("key", 42, envir = emptyenv()))),
          !called, identical(target$late, 4L))

# Publishing a binding is a side effect. It remains visible after
# cancellation or a later error, even when the job returns no heap.
job <- background({
    target$pending <- list(rep(2.5, 65536L), list(done = FALSE))
    repeat {}
})
while (!exists("pending", target, inherits = FALSE) && !resolved(job)) thread_poll()
invisible(gc())
stopifnot(!resolved(job), cancel(job),
          inherits(tryCatch(wait(job), error = identity), "thread_cancelled"))
stopifnot(rejected(background({
    target$committed <- list(letters, c(a = 1L, b = 2L))
    stop("later error")
})))
rm(job)
invisible(gc())
stopifnot(identical(target$pending, list(rep(2.5, 65536L), list(done = FALSE))),
          identical(target$committed, list(letters, c(a = 1L, b = 2L))))

# The key is chosen at run time. Each iteration writes a different binding.
send <- function(i) {
    value <- list(i, paste0("item-", i), rep(i, 1000L))
    target[[paste0("answer", i)]] <- value
    value
}
ids <- seq_len(128L)
values <- mtlapply(ids, send)
invisible(gc())
stopifnot(identical(unname(mget(paste0("answer", ids), envir = target)), values))
cat("Shared assignments, aliases, collection and cancellation passed\n")
