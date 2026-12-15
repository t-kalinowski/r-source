# The argument list is evaluated by the submitting interpreter. A closure
# reads free variables from its actual enclosing environment on the worker.
options(threads = 1L, warn = 2)
x <- 1
add <- function(y) y + 1
read_x <- function() x

# Control when either invocation can begin without using a timer.
block <- background(repeat {}, shared = FALSE)
while (thread_status(block) == "queued") {}
argument <- background(add, x)
lexical <- background(read_x)
stopifnot(!resolved(argument), !resolved(lexical))
x <- 2
invisible(gc())
stopifnot(cancel(block), identical(wait(argument), 2), identical(wait(lexical), 2))

# Bindings in a closure are looked up only on the branch taken.
forced <- FALSE
makeActiveBinding("unused", function() {
    forced <<- TRUE
    stop("unused binding was read")
}, globalenv())
choose <- function(use_x) if (use_x) x else unused
stopifnot(identical(wait(background(choose, TRUE)), 2), !forced)

# A local variable shadows the worker caller, and its defining frame
# remains reachable even when the caller drops its own reference to it.
factory <- function() {
    x <- 44L
    function() x
}
read_local <- factory()
answer <- background(read_local)
rm(read_local)
invisible(gc())
stopifnot(identical(wait(answer), 44L))

# Exercise the public sleep operation without using it for synchronization.
delayed <- function() {
    Sys.sleep(0.01)
    x
}
stopifnot(identical(wait(background(delayed)), 2))
cat("Explicit arguments and live lexical lookup across collection passed\n")
