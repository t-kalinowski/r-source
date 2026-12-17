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
              thread_info(probe)[["direct"]] == 1,
              identical(mtlapply(1:12, fn), lapply(1:12, fn)))
}
bad_path <- function() {
    tryCatch(list(file.path("bad", fsep = NA_character_)), error = conditionMessage)
}
stopifnot(is.character(bad_path()),
          identical(wait(background(bad_path)), bad_path()))

key <- paste0("shared_character_", Sys.getpid())
labels <- paste0(key, "_label_", seq_len(512L))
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
