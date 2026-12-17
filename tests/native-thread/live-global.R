# Experimental single-string publication into the session's global frame.
options(threads = 4L, threads.direct = TRUE, warn = 2L)

publish <- function() {
    before <- x
    .GlobalEnv$x <- paste0("f", "oo")
    list(before, x)
}
for (fn in list(publish, compiler::cmpfun(publish))) {
    x <- "previous"
    job <- background(fn)
    stopifnot(identical(wait(job), list("previous", "foo")),
              identical(x, "foo"), thread_info(job)[["direct"]] == 1)
}

# A reader keeps the old object while parked. Lookups after synchronization
# must see the new value, including a replacement of a cached function.
gate <- FALSE
x <- "before"
published_fun <- function() 7L
producer <- background({ while (!gate) {} ; TRUE })
reader <- background({
    old <- x
    was <- published_fun()
    wait(producer)
    list(old, x, was, tryCatch(published_fun(), error = function(e) FALSE))
})
while (!resolved(reader) && !thread_info(reader)[["waiting"]]) thread_poll()
stopifnot(thread_info(reader)[["waiting"]] == 1)
writer <- background({
    v <- paste0("a", "fter")
    .GlobalEnv$x <- v
    v[1] <- "private"
    .GlobalEnv$published_fun <- "replaced"
    v
})
stopifnot(identical(wait(writer), "private"), identical(x, "after"))
invisible(gc())
gate <- TRUE
stopifnot(identical(wait(reader), list("before", "after", 7L, FALSE)))

# Observe the write while the worker is running. Cancellation after the
# acknowledgement leaves the session's value intact.
x <- "pending"
job <- background({
    .GlobalEnv$x <- "published"
    repeat {}
})
while (identical(x, "pending") && !resolved(job)) thread_poll()
stopifnot(identical(x, "published"), !resolved(job), cancel(job),
          inherits(tryCatch(wait(job), error = identity), "thread_cancelled"),
          identical(x, "published"))
job <- background({
    .GlobalEnv$x <- "committed"
    stop("later error")
})
stopifnot(inherits(tryCatch(wait(job), error = identity), "thread_error"),
          identical(x, "committed"))

# Dynamic names, new bindings and inputs constructed on worker pages.
send <- function(i) {
    text <- paste0("caf\u00e9-", i)
    assign(paste0("answer", i), text, envir = .GlobalEnv)
    text
}
ids <- 1:64
keys <- paste0("answer", ids)
values <- mtlapply(ids, send)
invisible(gc())
stopifnot(identical(unname(mget(keys, envir = .GlobalEnv)), values),
          identical(unlist(values), paste0("caf\u00e9-", ids)))

# No callback may run in the session to perform the update.
rejected <- function(f) inherits(tryCatch(wait(f), error = identity), "thread_error")
hit <- FALSE
makeActiveBinding("hook", function(value) { hit <<- TRUE }, .GlobalEnv)
delayedAssign("later", { hit <<- TRUE; "late" }, assign.env = .GlobalEnv)
lockBinding("x", .GlobalEnv)
stopifnot(rejected(background(.GlobalEnv$x <- "locked")),
          rejected(background(.GlobalEnv$hook <- "active")),
          rejected(background(.GlobalEnv$later <- "too early")), !hit,
          identical(x, "committed"))
unlockBinding("x", .GlobalEnv)
other <- new.env()
stopifnot(rejected(background(.GlobalEnv$x <- 2L)),
          rejected(background(.GlobalEnv$x <- c("a", "b"))),
          rejected(background(.GlobalEnv$x <- c(a = "named"))),
          rejected(background(.GlobalEnv$x <- new.env())),
          rejected(background(.GlobalEnv$.Random.seed <- "rng")),
          rejected(background(other$x <- "other")), is.null(other$x),
          identical(x, "committed"))
cat("Single global string publication passed\n")
