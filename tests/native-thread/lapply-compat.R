options(warn = 2, threads = 2L)
inputs <- list(integer(), list(), setNames(list(), character()),
               setNames(as.list(1:6), letters[1:6]),
               list(a = 1L, b = NULL, c = 3L),
               c(one = 1, two = 2, three = 3))
fun <- function(x, offset, multiply = 2L) {
    if (is.null(x)) NULL else (x + offset) * multiply
}
for (x in inputs) {
    expected <- lapply(x, fun, offset = 10L, multiply = 3L)
    actual <- mtlapply(x, fun, offset = 10L, multiply = 3L)
    stopifnot(identical(actual, expected))
}
stopifnot(identical(mtlapply(list(a = 1L, b = 2L), function(x) NULL),
                    lapply(list(a = 1L, b = 2L), function(x) NULL)))
stopifnot(identical(mtlapply(1:6, identity), lapply(1:6, identity)))
stopifnot(identical(mtlapply(1:6, "identity"), lapply(1:6, "identity")))

# FUN may keep the apply frame alive after the loop has returned.
capture <- function(item) {
    caller <- parent.frame()
    arg <- substitute(item)
    function() list(item, arg, caller$X, caller$FUN)
}
x <- list(quote(a + b), NULL, 3L)
for (fn in list(capture, compiler::cmpfun(capture))) {
    expected <- lapply(x, fn)
    actual <- mtlapply(x, fn)
    invisible(gc())
    for (i in seq_along(x))
        stopifnot(identical(actual[[i]](), expected[[i]]()))
}
stopifnot(identical(mtlapply(x, bquote), lapply(x, bquote)))

# An as.list() method can return a list that still has a class.
# lapply() copies its names attribute without calling a names() method.
as.list.named_input <- function(x, ...) x
names.named_input <- function(x) c("first", "second")
x <- structure(list(a = 1L, b = 2L), class = "named_input")
for (width in c(1L, 2L)) {
    options(threads = width)
    stopifnot(identical(mtlapply(x, identity), lapply(x, identity)))
}

# Forwarded arguments remain promises. Parallel calls may first use
# different arguments in either order, but each value is shared.
pick <- function(i, a, b, unused) c(i, a, b)
forward <- function(x, ...) mtlapply(x, pick, ...)
for (width in c(1L, 4L)) {
    options(threads = width)
    for (x in list(1:6, integer())) {
        seen <- character()
        record <- function(name, value) {
            if (width > 1L) stopifnot(thread_info()$pending > 0L)
            seen <<- c(seen, name)
            value
        }
        out <- forward(x, b = record("b", 1L), unused = stop("unused"),
                       a = record("a", 3L))
        stopifnot(identical(sort(seen), if (length(x)) c("a", "b") else character()),
                  identical(out, lapply(x, pick, a = 3L, b = 1L, unused = stop("unused"))),
                  identical(mtlapply(x, function(i, y) substitute(y), y = stop("unused")),
                            lapply(x, function(i, y) substitute(y), y = stop("unused"))))
    }
}

# Forwarding a promise from inside its own evaluation is recursive.
# The map cannot wait for another input to complete this promise.
recursive <- function(map, read) {
    run <- NULL
    forward <- function(...) {
        run <<- function() map(1L, read, ...)
        ..1
    }
    tryCatch(forward(run()), error = identity)
}
direct <- function(i, y) y
expected <- recursive(lapply, direct)
stopifnot(inherits(expected, "error"))
for (read in list(direct, function(i, y) wait(background(y)),
                  function(i, ...) wait(background(..1)))) {
    actual <- recursive(mtlapply, read)
    stopifnot(inherits(actual, "error"),
              identical(conditionMessage(actual), conditionMessage(expected)))
}

# Direct and forwarded uses of a formal can refer to one promise.
# Occupy one slot so the helper returning 47L can only run after the
# second reader has requested y and released the remaining slot.
options(threads = 2L)
held <- background(repeat {})
while (thread_status(held) == "queued") thread_poll()
twice <- function(...) mtlapply(1:2, read, ..., ...)
named <- function(arg) mtlapply(1:2, read, x = arg, y = arg)
separate <- function(left, right) mtlapply(1:2, read, x = left, y = right)
converge <- function(arg) separate(arg, arg)
take_second <- function(...) mtlapply(1:2, read, x = ..2, y = ..2)
position <- function(...) take_second(stop("unused"), ...)
maps <- list(twice, named, compiler::cmpfun(named), converge, position)
for (map in maps) for (child in c(FALSE, TRUE)) {
    gate <- new.env(parent = emptyenv())
    gate$started <- FALSE
    count <- 0L
    read <- function(i, x, y) {
        if (i == 1L) return(x)
        second <- function() {
            gate$started <- TRUE
            y
        }
        if (child) wait(background(second)) else second()
    }
    answer <- map({
        count <- count + 1L
        while (!gate$started) thread_poll()
        value <- wait(background(47L))
        thread_poll()
        value
    })
    stopifnot(count == 1L, identical(answer, list(47L, 47L)))
}
stopifnot(cancel(held))

# An active binding must see the same reads as in lapply, even
# when the first read waits for the second.
active <- function(map) {
    count <- 0L
    makeActiveBinding("arg", function() {
        count <<- count + 1L
        if (identical(map, mtlapply)) while (count == 1L) thread_poll()
        47L
    }, environment())
    answer <- map(1:2, function(i, x, y) if (i == 1L) x else y, x = arg, y = arg)
    list(answer, count)
}
for (fun in list(active, compiler::cmpfun(active)))
    stopifnot(identical(fun(mtlapply), fun(lapply)))

cat("mtlapply names, lazy dots, empty inputs and NULL results passed\n")
