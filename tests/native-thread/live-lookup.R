# The argument list is evaluated by the submitting interpreter. A closure
# reads free variables from its actual enclosing environment on the worker.
options(threads = 1L, warn = 2)
x <- 1
add <- function(y) y + 1
read_x <- function() x

# Control when either invocation can begin without using a timer.
block <- background(repeat {})
while (thread_status(block) == "queued") {}
argument <- background(add, x)
lexical <- background(read_x)
stopifnot(!resolved(argument), !resolved(lexical))
x <- 2
invisible(gc())
stopifnot(cancel(block), identical(wait(argument), 2), identical(wait(lexical), 2))
# Only the value of x needs a root. The session always owns .GlobalEnv.
stopifnot(thread_info(lexical)[["peak_roots"]] == 1L)

# A primitive is already held for the life of the session. Rebinding
# the same name to an ordinary closure must still lend the new value.
read_alias <- function() alias
for (alias in list(length, `if`, function() 42L)) {
    job <- background(read_alias)
    stopifnot(identical(wait(job), alias),
              thread_info(job)[["peak_roots"]] == as.integer(!is.primitive(alias)))
}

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

# The starting environment and lookup mode matter. A new private binding
# takes precedence even when this invocation already read the shared name.
weight <- 2.5
shadow <- function() {
    first <- weight
    weight <- 7
    list(first, weight)
}
masked <- local({
    sum <- 11L
    function() list(sum, sum(1L, 2L), sum)
})
other <- local({ weight <- 9; function() weight })
pair <- function() list(weight, other(), weight)
stopifnot(identical(wait(background(shadow)), list(2.5, 7)),
          identical(wait(background(masked)), list(11L, 3L, 11L)),
          identical(wait(background(pair)), list(2.5, 9, 2.5)))

# An extra free variable in the loop means one extra lookup per
# iteration. Repeated references to the same object need only one root.
invisible(compiler::enableJIT(0L))
repeat_read <- function(n) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    total
}
supplied <- function(n, weight) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    total
}
read_cost <- function(n, local = FALSE) {
    job <- if (local) background(supplied, n, weight) else background(repeat_read, n)
    stopifnot(identical(wait(job), n * weight))
    thread_info(job)
}
short <- read_cost(4096L)
long <- read_cost(8192L)
stopifnot(short[["lookups"]] - read_cost(4096L, TRUE)[["lookups"]] == 4096L,
          long[["lookups"]] - read_cost(8192L, TRUE)[["lookups"]] == 8192L,
          long[["peak_roots"]] == short[["peak_roots"]])

# Wait for the reader to reach its loop, then break the only
# session binding to the saved value. No elapsed-time assumptions.
gate <- TRUE
save_value <- function() {
    held <- x
    while (!gate) {}
    list(held, x)
}
control <- background(save_value)
stopifnot(identical(wait(control), list(x, x)))
gate <- FALSE
x <- rep(3.5, 65536L)
job <- background(save_value)
while (!resolved(job) && thread_info(job)[["lookups"]] <= thread_info(control)[["lookups"]])
    thread_poll()
stopifnot(!resolved(job))
rm(x)
invisible(gc())
x <- rep(7.5, 65536L)
gate <- TRUE
saved <- wait(job)
rm(job)
invisible(gc())
stopifnot(identical(saved, list(rep(3.5, 65536L), x)))
x <- 2

# Exercise the public sleep operation without using it for synchronization.
delayed <- function() {
    Sys.sleep(0.01)
    x
}
stopifnot(identical(wait(background(delayed)), 2))

# Re-evaluate the same symbols after a wait. The session makes the
# changes while the reader is parked, so no reads race the assignments.
options(threads = 2L)
read_twice <- function(gate) {
    held <- value
    first <- operation()
    wait(gate)
    list(held, value, first, operation())
}
for (fn in list(read_twice, compiler::cmpfun(read_twice))) {
    go <- FALSE
    value <- 10L
    operation <- function() 1L
    producer <- background({ while (!go) {} ; TRUE })
    reader <- background(fn, producer)
    while (!resolved(reader) && !thread_info(reader)[["waiting"]]) thread_poll()
    stopifnot(thread_info(reader)[["waiting"]] == 1)
    value <- 20L
    operation <- function() 2L
    go <- TRUE
    stopifnot(identical(wait(reader), list(10L, 20L, 1L, 2L)))
}
cat("Explicit arguments and live lexical lookup across collection passed\n")
