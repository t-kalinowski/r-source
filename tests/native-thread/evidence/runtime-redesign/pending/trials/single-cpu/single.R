# Run under taskset on one logical CPU in a fresh R process.
options(threads = 1L, warn = 2L)
stopifnot(length(parallel::mcaffinity()) == 1L, thread_info()$workers == 0L)
invisible(compiler::enableJIT(0L))

# The second worker must start a queued task when the width changes.
gate <- new.env(parent = emptyenv())
gate$go <- FALSE
held <- background({
    while (!gate$go) {}
    21L
})
while (thread_status(held) == "queued") thread_poll()
release <- background({
    gate$go <- TRUE
    wait(held) + 21L
})
stopifnot(thread_status(held) == "running", thread_status(release) == "queued")
options(threads = 2L)
stopifnot(identical(wait(release), 42L), identical(wait(held), 21L),
          thread_info()$workers == 2L)

# Both inputs must run before either can return. A requested promise
# starts another future while the map is active.
visit <- function(i, token) {
    if (i == 1L) {
        gate$first <- TRUE
        while (!gate$second) {}
    } else {
        gate$second <- TRUE
        while (!gate$first) {}
    }
    token + i
}
for (f in list(visit, compiler::cmpfun(visit))) {
    gate$first <- gate$second <- FALSE
    forced <- 0L
    values <- mtlapply(1:2, f, token = {
        forced <- forced + 1L
        invisible(gc())
        wait(background(40L))
    })
    stopifnot(identical(values, list(41L, 42L)), forced == 1L,
              gate$first, gate$second)
}

# Cancellation releases the only eligible slot. The next job needs a
# session reply before the caller can collect its result.
options(threads = 1L)
busy <- background(repeat {})
while (thread_status(busy) == "queued") thread_poll()
queued <- background({
    gate$answer <- 42L
    gate$answer
})
stopifnot(thread_status(queued) == "queued", cancel(busy),
          identical(wait(queued), 42L), gate$answer == 42L,
          inherits(tryCatch(wait(busy), error = identity), "thread_cancelled"),
          thread_info()$pending == 0L)
cat("Resize, two-way map, nested wait and cancellation passed on one CPU\n")
