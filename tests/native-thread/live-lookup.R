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
stopifnot(thread_info(lexical)[["lookups"]] == 1L,
          !("peak_roots" %in% names(thread_info(lexical))))

# A primitive is already held for the life of the session. Rebinding
# the same name to an ordinary closure must still lend the new value.
read_alias <- function() alias
for (alias in list(length, `if`, function() 42L)) {
    job <- background(read_alias)
    stopifnot(identical(wait(job), alias),
              thread_info(job)[["lookups"]] == 1L,
              thread_info(job)[["session_requests"]] == 0)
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

invisible(compiler::enableJIT(0L))

# A returned closure keeps its worker frame. An operator can already
# be a formal or acquire a local binding while the function runs.
formal_mask <- function(`+`) function(x) x + 2L
local_mask <- function(op) {
    `+` <- op
    function(x) x + 2L
}
for (make_mask in list(formal_mask, local_mask, compiler::cmpfun(formal_mask),
                       compiler::cmpfun(local_mask))) {
    masked <- wait(background(make_mask, `-`))
    invisible(gc())
    stopifnot(identical(masked(40L), 38L))
}

# The parser also uses the special symbol flag on the right of a pipe.
parse_operator <- function() tryCatch(parse(text = "1 |> `+`(2)"), error = identity)
stopifnot(inherits(wait(background(parse_operator)), "unsupportedInPipe"))

# An extra free variable in the loop means one extra lookup per
# iteration. Repeated references do not require a session request.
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
          long[["session_requests"]] == 0, short[["session_requests"]] == 0)

# The caller stays in R for the entire computation. Polling a future
# must not send lexical reads to the caller or put every lookup through
# timed dispatch. There are no binding changes while the caller polls.
for (fn in list(repeat_read, compiler::cmpfun(repeat_read))) {
    active <- background(fn, 4096L)
    while (!resolved(active)) thread_poll()
    info <- thread_info(active)
    stopifnot(identical(wait(active), 4096L * weight),
              info[["session_requests"]] == 0,
              info[["timed_requests"]] < info[["lookups"]])
}

# Finishing a read-only job should not close the shared tables to
# unrelated readers. All names, strings and code are already warm.
complete_read <- function() {
    before <- thread_info()$table_updates
    stopifnot(identical(wait(background(repeat_read, 4L)), 4L * weight))
    thread_info()$table_updates - before
}
invisible(complete_read())
invisible(gc())
stopifnot(complete_read() == 0)

# The session's own arguments to resolved() and thread_poll() are
# private. Repeating those calls must not exclude unrelated readers.
invisible(gc())
spin <- background(repeat {})
while (thread_status(spin) == "queued") {}
poll_cost <- function(n) {
    force(n)
    before <- thread_info()$table_updates
    for (i in seq_len(n)) {
        if (resolved(spin)) stop("unexpected completion")
        thread_poll()
    }
    thread_info()$table_updates - before
}
invisible(poll_cost(1L))
stopifnot(is.numeric(thread_info()$table_updates),
          identical(poll_cost(1L), poll_cost(100L)), cancel(spin),
          inherits(tryCatch(wait(spin), error = identity), "thread_cancelled"))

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

# Start the compiled call on the pool, before the session resolves list().
# A frame-only search must ignore any location found through inheritance.
options(threads = 4L)
items <- 1:32
make <- compiler::cmpfun(function(i) list(i))
read <- compiler::cmpfun(function(i) list)
in_frame <- function(i) get0("list", envir = globalenv(), inherits = FALSE)
expected <- lapply(items, base::list)
list <- 0L
rm(list = "list", envir = globalenv())
stopifnot(identical(mtlapply(items, make), expected),
          identical(lapply(items, make), expected),
          identical(mtlapply(items, in_frame), rep(base::list(NULL), length(items))))

# Values and calls share a search path, but a call skips a non-function.
# Warm it in both directions, then change the search path itself.
list <- 42L
stopifnot(identical(mtlapply(items, read), rep(base::list(42L), length(items))),
          identical(mtlapply(items, in_frame), rep(base::list(42L), length(items))),
          identical(mtlapply(items, make), expected))
list <- function(i) i + 1L
stopifnot(identical(lapply(items, make), as.list(items + 1L)),
          identical(mtlapply(items, make), as.list(items + 1L)))
rm(list = "list", envir = globalenv())
attach(base::list(list = function(i) i - 1L), name = "mask", warn.conflicts = FALSE)
stopifnot(identical(mtlapply(items, make), as.list(items - 1L)),
          identical(lapply(items, make), as.list(items - 1L)))
detach("mask")
invisible(gc())
stopifnot(identical(mtlapply(items, make), expected))

# The first call and the write happen in the same map invocation. Keep the
# old value alive across replacement and read the new one on both threads.
replace <- compiler::cmpfun(function(i) {
    held <- list(i)
    .GlobalEnv$list <- function(x) x + 7L
    base::list(held, list(i))
})
got <- mtlapply(1L, replace)
stopifnot(identical(list(2L), 9L),
          identical(got, base::list(base::list(base::list(1L), 8L))))
rm(list = "list", envir = globalenv())
stopifnot(identical(mtlapply(items, make), expected))

# More names than cache slots. Look them up in a different order after
# collection, first through the search path and then with a global mask.
keys <- paste0(".location.", seq_len(32768L))
symbols <- lapply(keys, as.name)
values <- as.list(seq_along(keys))
lookup <- compiler::cmpfun(function(s) eval(s))
check <- function(expected) {
    stopifnot(identical(mtlapply(symbols, lookup), expected))
    invisible(gc())
    stopifnot(identical(lapply(rev(symbols), lookup), rev(expected)))
}
attach(setNames(values, keys), name = "wide", warn.conflicts = FALSE)
check(values)
invisible(list2env(setNames(rev(values), keys), envir = globalenv()))
check(rev(values))
rm(list = keys, envir = globalenv())
check(values)
detach("wide")
invisible(gc())
stopifnot(!exists(keys[[1L]], inherits = TRUE))
cat("Explicit arguments and live lexical lookup across collection passed\n")
