options(threads = 2L, warn = 2)
library(threadpolicy)
first <- function(x) x[[1L]]

# Read only the requested labels, even when R stores a deferred numeric
# conversion. Neither side should have to expand a million elements.
ends <- function(x) c(x[[1L]], x[[length(x)]])
text <- as.character(seq_len(1000000L))
job <- background(ends, text)
stopifnot(identical(wait(job), c("1", "1000000")),
          thread_info(job)[["peak_heap_bytes"]] < 1e6, !native_materialized(text))

# The conversion retains the decimal mark and scientific penalty at creation.
saved <- options(scipen = 10L, OutDec = ",")
numbers <- c(1.25, 1e-6, NA_real_, NaN, -Inf, 3.14)
labels <- as.character(numbers)
options(saved)
probe <- function(x) {
    original <- x[seq_along(x)]
    x[1L] <- "worker"
    list(original, x, as.character(1.25))
}
expected <- probe(labels)
stopifnot(identical(expected[[1L]][[1L]], "1,25"))
for (fun in list(probe, compiler::cmpfun(probe))) {
    job <- background(fun, labels)
    invisible(gc())
    stopifnot(identical(wait(job), expected), identical(labels[[1L]], "1,25"))
}
invisible(native_replace_strings(labels))
stopifnot(native_materialized(labels),
          identical(wait(background(ends, labels)), rep("replacement", 2L)))

# Conversion in the worker should share the same compact representation
# through handoff. Check both mutation and reads after a later GC.
convert <- function(n) as.character(seq_len(n))
job <- background(convert, 8192L)
labels <- wait(job)
stopifnot(!native_materialized(labels), thread_info(job)[["requests"]] < 100L)
rm(job)
invisible(gc())
stopifnot(identical(ends(labels), c("1", "8192")))
edit <- function(x) {
    y <- as.character(x)
    before <- y[[2L]]
    y[2L] <- "second"
    list(before, y)
}
stopifnot(identical(wait(background(edit, 1:5)), edit(1:5)))
saved <- options(scipen = 10L, OutDec = ",")
job <- background(as.character, numbers)
answer <- wait(job)
expected <- as.character(numbers)
options(saved)
stopifnot(!native_materialized(answer), identical(answer, expected))
slice <- function(x) x[c(4L, 2L, NA_integer_, 1L)]
subset <- wait(background(slice, answer))
stopifnot(!native_materialized(subset), identical(subset, slice(expected)))

# Integer and double ranges have immutable descriptors. Reading them does
# not populate the session's expansion cache. Writes use a private copy.
inspect_range <- function(x)
    list(length(x), x[[1L]], x[[length(x)]], x[2:4], sum(x), min(x), max(x))
replace_first <- function(x) {
    x[[1L]] <- 5L
    x
}
arithmetic <- function(x) x + x
for (x in list(1:100000, 100000:1, as.double(1:100000), as.double(100000:1))) {
    stopifnot(!native_materialized(x))
    readers <- list(background(inspect_range, x),
                    background(compiler::cmpfun(inspect_range), x))
    answers <- lapply(readers, wait)
    changed <- wait(background(replace_first, x))
    twice <- wait(background(arithmetic, x))
    stopifnot(!native_materialized(x), identical(answers[[1L]], answers[[2L]]),
              identical(answers[[1L]], inspect_range(x)),
              identical(changed, replace_first(x)), x[[1L]] != 5L,
              identical(twice, x + x))
}

# Adding attributes to large vectors can introduce base ALTREP wrappers.
# Both the original and its attributes must survive an independent write.
named <- function(x) setNames(x, rep(c("a", "b"), length.out = length(x)))
peek <- function(x) list(length(x), x[[1L]], x[[length(x)]], x[3:6], names(x))
e <- new.env()
for (data in list(1:1000, as.double(1:1000), rep(TRUE, 1000L),
                  rep(1+2i, 1000L), raw(1000L), rep("a", 1000L),
                  rep(list(e), 1000L))) {
    x <- named(data)
    job <- background(peek, x)
    invisible(gc())
    stopifnot(identical(wait(job), peek(x)))
}
x <- named(1:1000)
stopifnot(identical(wait(background(replace_first, x)), replace_first(x)),
          identical(wait(background(arithmetic, x)), x + x), x[[1L]] == 1L)

# Obtaining a pointer locks the wrapper. Its storage must stay exclusively
# owned even across a worker read and a second native pointer request.
x <- named(rep(1.5, 1000L))
stopifnot(native_materialized(x), identical(wait(background(peek, x)), peek(x)),
          native_materialized(x))

# Drop temporary references so the first pointer request locks the
# original deferred string vector in its attribute wrapper.
x <- named(as.character(1:1000))
invisible(gc())
stopifnot(!native_materialized(x), identical(wait(background(first, x)), "1"),
          !native_materialized(x))

# A native write can replace the backing vector while a worker retains
# the original wrapper. The next read must see the replacement.
gate <- new.env(parent = emptyenv())
gate$ready <- gate$resume <- FALSE
values <- named(as.double(1:1000))
labels <- named(as.character(1:1000))
items <- named(rep(list(1L), 1000L))
observe <- function(x, y, z) {
    before <- list(x[[1L]], y[[1L]], z[[1L]], stats::var(x))
    gate$ready <- TRUE
    while (!gate$resume) {}
    list(before, list(x[[1L]], y[[1L]], z[[1L]], stats::var(x)))
}
job <- background(observe, values, labels, items)
while (!gate$ready && !resolved(job)) thread_poll()
stopifnot(gate$ready)
invisible(native_mutate(values, 42))
invisible(native_replace_strings(labels))
native_clear_first(items)
invisible(gc())
gate$resume <- TRUE
stopifnot(identical(wait(job), list(list(1, "1", 1L, stats::var(1:1000)),
                                    list(42, "replacement", NULL, stats::var(values)))))

# Workers can read base wrappers without a session request for each
# length or element. Keep the converted strings interned for this check.
for (x in list(named(as.character(1:1000)), named(1:1000), named(as.double(1:1000)))) {
    expected <- lapply(x, identity)
    before <- thread_info()$session_requests
    answer <- mtlapply(x, identity)
    stopifnot(identical(answer, expected), thread_info()$session_requests == before)
}

read_names <- function(x) names(x)
e$a <- 1L
stopifnot(identical(wait(background(read_names, e)), "a"))
add_name <- function(x) { x$b <- 2L; names(x) }
stopifnot(identical(wait(background(add_name, e)), names(e)),
          identical(sort(names(e)), c("a", "b")), identical(e$b, 2L))
local_names <- function() {
    env <- new.env()
    env$a <- 1L
    names(env)
}
stopifnot(identical(wait(background(local_names)), "a"))

# Ranges created on a worker retain their compact representation through
# transfer. The session takes over dispatch after the future is gone.
generate <- function(start, end) start:end
for (start in c(100000L, 3e9)) {
    job <- background(generate, start, start - 99999)
    range <- wait(job)
    stopifnot(thread_info(job)[["peak_heap_bytes"]] < 100000)
    rm(job)
    invisible(gc())
    stopifnot(!native_materialized(range), identical(range, start:(start - 99999)))
}

danger <- function() .Call("unsupported")
message <- tryCatch(wait(background(danger)), thread_error = conditionMessage)
stopifnot(identical(message, tryCatch(danger(), error = conditionMessage)))
stopifnot(identical(wait(background(first, list(12L))), 12L))
cat("Shared ALTREP and native boundaries passed\n")
