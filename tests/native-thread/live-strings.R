# Also run under Helgrind. Installing a symbol with the same spelling
# as a borrowed string must not write into the string's encoding flags.
options(threads = 2L, warn = 2)

# file.path joins strings without consulting the process directory.
paths <- function(i) {
    list(file.path("results", c("a", "b"), i),
         file.path("data", c("caf\u00e9", NA_character_), fsep = "::"),
         file.path("empty", character()))
}
for (fn in list(paths, compiler::cmpfun(paths))) {
    probe <- background(fn, 1L)
    stopifnot(identical(wait(probe), fn(1L)),
              identical(mtlapply(1:12, fn), lapply(1:12, fn)))
}
bad_path <- function() {
    tryCatch(list(file.path("bad", fsep = NA_character_)), error = conditionMessage)
}
stopifnot(is.character(bad_path()),
          identical(wait(background(bad_path)), bad_path()))

key <- paste0("shared_character_", Sys.getpid())
labels <- paste0(key, "_label_", seq_len(512L))

# Appending a symbol cannot invalidate another reader's bucket chain.
# Use pre-existing strings so this comparison cannot resize the string table.
install_cost <- compiler::cmpfun(function(keys) {
    force(keys)
    before <- thread_info()$table_updates
    invisible(lapply(keys, as.symbol))
    thread_info()$table_updates - before
})
unseen <- paste0(key, "_symbol_", seq_len(128L))
string_cost <- compiler::cmpfun(function(prefix) {
    force(prefix)
    before <- thread_info()$table_updates
    keys <- paste0(prefix, seq_len(128L))
    list(thread_info()$table_updates - before, keys)
})
invisible(install_cost("x"))
invisible(string_cost("warm"))
invisible(gc())
spin <- background(repeat {})
while (thread_status(spin) == "queued") {}
first <- install_cost(unseen)
again <- install_cost(unseen)
stopifnot(identical(first, again))
fresh <- string_cost(key)
reused <- string_cost(key)
# One resize is possible. New entries alone never exclude readers.
stopifnot(identical(fresh[[2L]], reused[[2L]]), fresh[[1L]] <= reused[[1L]] + 1)

# Strings are weak entries. Keep the original spellings alive and
# repeatedly reconstruct them and their symbols while the caller runs.
spell <- function(prefix, n) {
    keys <- paste0(prefix, "_symbol_", seq_len(n))
    list(keys, lapply(keys, as.symbol))
}
expected <- spell(key, length(unseen))
invisible(wait(background(spell, key, length(unseen))))
job <- background(spell, key, length(unseen))
while (!resolved(job)) thread_poll()
stopifnot(identical(wait(job), expected), thread_info(job)[["session_requests"]] == 0,
          cancel(spin),
          inherits(tryCatch(wait(spin), error = identity), "thread_cancelled"))

# A new spelling can be created on a worker. Competing creators must
# return the same cached string, even if one job exits immediately.
create <- function(prefix) paste0(prefix, "_new_", seq_len(128L))
invisible(wait(background(create, "warm")))
invisible(gc())
first <- background(create, key)
second <- background(create, key)
while (!resolved(first) || !resolved(second)) thread_poll()
one <- wait(first)
two <- wait(second)
stopifnot(thread_info(first)[["session_requests"]] == 0,
          thread_info(second)[["session_requests"]] == 0)
rm(first, second)
invisible(gc())
stopifnot(identical(one, two), identical(one, create(key)),
          identical(match(one, two), seq_along(one)),
          identical(unique(c(one, two, create(key))), one))

# Force growth and collection of the weak string table while jobs
# generate the same names as the caller, including non-ASCII strings.
grow <- function(prefix) paste0(prefix, "_caf\u00e9_", seq_len(70000L))
first <- background(grow, key)
second <- background(grow, key)
expected <- grow(key)
invisible(gc())
stopifnot(identical(wait(first), expected), identical(wait(second), expected),
          identical(unique(c(wait(first), wait(second), expected)), expected))
rm(first, second, expected)
invisible(gc())

compare <- function(x) {
    matches <- x == "different"
    while (active) matches <- x == "different"
    matches
}
active <- FALSE
control <- background(compare, labels)
stopifnot(identical(wait(control), rep(FALSE, length(labels))))
active <- TRUE
reader <- background(compare, labels)
while (!resolved(reader) && thread_info(reader)[["lookups"]] <= thread_info(control)[["lookups"]])
    thread_poll()
stopifnot(!resolved(reader))
e <- new.env(hash = TRUE)
for (label in labels) assign(label, 23L, envir = e)
active <- FALSE
stopifnot(identical(wait(reader), rep(FALSE, length(labels))),
          identical(unname(unlist(mget(labels, e))), rep(23L, length(labels))))

# Lazy loading and unserialize() recover canonical strings and primitives.
# A reader can already hold the very object being recovered.
scan <- function(op, x) {
    total <- 0L
    while (active) {
        total <- op(total, 1L)
        if (x[[1L]] == "not present") stop("unexpected match")
    }
    total
}
wire <- serialize(list(`+`, labels), NULL)
active <- FALSE
control <- background(scan, `+`, labels)
stopifnot(identical(wait(control), 0L))
active <- TRUE
reader <- background(scan, `+`, labels)
while (!resolved(reader) && thread_info(reader)[["lookups"]] <= thread_info(control)[["lookups"]])
    thread_poll()
stopifnot(!resolved(reader))
for (i in 1:20) restored <- unserialize(wire)
active <- FALSE
stopifnot(wait(reader) > 0L, identical(restored, list(`+`, labels)))

# Bind the same newly interned symbols in private hash tables. Growing a
# local table must never change the shared strings or the other frame.
store <- function(keys) {
    env <- new.env(hash = TRUE, parent = environment(), size = 3L)
    for (i in seq_len(length(keys))) env[[keys[[i]]]] <- i
    env
}
keys <- paste0(key, "_", seq_len(64L))
jobs <- list(background(store, keys), background(store, keys))
frames <- lapply(jobs, wait)
stopifnot(!identical(frames[[1L]], frames[[2L]]))
for (frame in frames)
    stopifnot(identical(unname(unlist(mget(keys, frame))), seq_along(keys)))
cat("Interning, concurrent string comparison and private hash tables passed\n")
