options(threads = 1L, threads.direct = TRUE, warn = 2)

# Keep the only worker occupied until after submission. A supplied
# argument is eager. A symbol in an expression is a later lexical read.
spin <- function() repeat {}
gate <- background(spin)
while (thread_status(gate) == "queued") {}
x <- 1L
add <- function(y) y + 1L
read <- function() x
argument <- background(add, x)
expression <- background(add(x))
bare <- background(read)
returned <- background({ read })
x <- 2L
invisible(gc())
stopifnot(cancel(gate), identical(wait(argument), 2L),
          identical(wait(expression), 3L), identical(wait(bare), 2L),
          identical(environment(wait(returned)), globalenv()),
          thread_info(expression)[["direct"]] == 1,
          thread_info()$snapshot_workers == 0L)

# The first read of x can happen after execution has already begun.
ready <- FALSE
job <- background({ while (!ready) {}; x })
while (!resolved(job) && thread_info(job)[["lookups"]] < 12L) thread_poll()
stopifnot(!resolved(job))
x <- 5L
ready <- TRUE
stopifnot(identical(wait(job), 5L))

# Keep the supplied parent and a fresh assignment frame. Returning a
# closure keeps that frame alive without capturing the rest of the caller.
e <- new.env(parent = baseenv())
e$x <- 6L
make <- background({ x <- x + 1L; function() x }, envir = e)
f <- wait(make)
rm(make)
invisible(gc())
stopifnot(identical(parent.env(environment(f)), e), f() == 7L, e$x == 6L)
denied <- background({ x <<- 0L }, envir = e)
stopifnot(inherits(tryCatch(wait(denied), error = identity), "thread_error"),
          e$x == 6L)

seen <- FALSE
makeActiveBinding("hidden", function() seen <<- TRUE, e)
stopifnot(identical(wait(background(if (TRUE) x else hidden, envir = e)), 6L))
denied <- background(hidden, envir = e)
stopifnot(inherits(tryCatch(wait(denied), error = identity), "thread_error"), !seen)
stopifnot(identical(withVisible(wait(background(invisible(NULL)))),
                    withVisible(invisible(NULL))))

options(threads.direct = NA)
err <- tryCatch(background(1L), error = identity)
stopifnot(inherits(err, "error"), grepl("threads.direct", conditionMessage(err), fixed = TRUE))
cat("Direct expressions use lexical parents, delayed reads and fresh frames\n")
