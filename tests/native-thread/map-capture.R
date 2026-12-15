library(threadpolicy)
options(threads = 3L, warn = 2)

# The same lexical data is referenced both in the closure and through a
# delayed argument. An ALTREP list makes the number of captures observable.
visits <- integer()
payload <- rep(7, 100000L)
tables <- native_lazy_list(2L, function(i) {
    visits <<- c(visits, i)
    list(offset = i, data = payload)
})
compute <- function(i, extra, unused) {
    tables[[1L]]$data[[i]] + extra[[2L]]$offset
}
apply_all <- function() mtlapply(seq_len(4097L), compute, tables, stop("unused"))
expected <- as.list(rep(9, 4097L))
stopifnot(identical(apply_all(), expected), identical(visits, 1:2))
visits <- integer()
stopifnot(identical(native_callback(apply_all), expected), identical(visits, 1:2))

# Preserve aliases between list elements and lexical bindings. Each worker
# sees the same immutable input. Returned closures retain the right index.
e <- new.env(parent = emptyenv())
e$n <- 17L
xs <- rep(list(e), 1024L)
compare <- function(arg) identical(e, arg) && environmentIsLocked(arg)
stopifnot(all(unlist(mtlapply(xs, compare))))
factory <- function(i) function() i
fs <- mtlapply(setNames(1:1024, paste0("row", 1:1024)), factory)
stopifnot(identical(vapply(fs, function(f) f(), 0L), setNames(1:1024, names(fs))),
          identical(names(fs), paste0("row", 1:1024)))

# A shared input graph can contain dependencies. Every batch holds the
# predecessor until it has captured its own result.
f <- background(rep(10L, 4097L))
stopifnot(identical(mtlapply(1:4097, function(i) wait(f)[i] + i), as.list(11:4107)))
rm(f, fs, xs, e, tables, payload)
invisible(gc())
thread_poll()
stopifnot(thread_info()$pending == 0L, thread_info()$live_tasks == 0L,
          thread_info()$pinned_bytes == 0, thread_info()$snapshot_bytes == 0)

# Only the last slice contains the nested list. With one worker held
# busy, the first seven slices share a known GC high-water mark. No
# slice should allocate a pointer per node in another slice's graph.
options(threads = 2L)
busy <- background(repeat {}, shared = FALSE)
while (thread_status(busy) == "queued") {}
n <- 131072L
values <- vector("list", 8L)
values[[8L]] <- lapply(seq_len(n), function(i) list(i))
measure <- function(value) {
    if (is.null(value)) gc()[2L, "max used"]
    else value[[length(value)]][[1L]]
}
before <- wait(background(gc(reset = TRUE)[2L, "max used"]))
observed <- mtlapply(values, measure)
stopifnot(cancel(busy), identical(observed[[8L]], n),
          all(unlist(observed[1:7]) - before < n / 8))
cat("One lexical snapshot per map, aliases, closures and future inputs passed\n")
