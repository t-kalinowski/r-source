options(threads = 3L, warn = 2)
offset <- 40L
add <- function(x) x + offset
scope <- list2env(list(add = 9L), parent = globalenv())
lookup <- function(key) {
    offset <- 1L
    list(get(key, envir = scope), get(key, mode = "function", envir = scope)(2L),
         exists("offset", envir = scope, inherits = FALSE),
         mget(c(key, "offset"), envir = scope, inherits = TRUE),
         get0("absent", ifnotfound = 41L), get("offset"), get0("offset"),
         as.environment(1L), as.environment("package:stats"))
}
for (fn in list(lookup, compiler::cmpfun(lookup))) {
    jobs <- lapply(1:6, function(i) background(fn, "add"))
    invisible(gc())
    for (job in jobs) stopifnot(identical(wait(job), fn("add")))
}

# exists(mode = "any") can answer without invoking an active binding
# or forcing a shared user promise. The first actual read forces it.
called <- FALSE
delayedAssign("later", { called <<- TRUE; 9L }, assign.env = scope)
makeActiveBinding("active", function() { called <<- TRUE; 11L }, scope)
for (key in c("later", "active"))
    stopifnot(isTRUE(wait(background(exists(key, envir = scope)))), !called)
problem <- tryCatch(wait(background(get("active", envir = scope))), error = identity)
stopifnot(inherits(problem, "thread_error"), !called)
stopifnot(identical(wait(background(get("later", envir = scope))), 9L), called)
called <- FALSE

# Mutating local frames is ordinary R. Removing a local binding exposes
# its lexical parent. Rebinding it shadows that parent again.
edit <- function(key) {
    e <- list2env(list(n = 1L), parent = emptyenv())
    child <- new.env(parent = e)
    assign("n", 2L, envir = child, inherits = TRUE)
    assign(key, e$n)
    first <- offset
    rm(list = key)
    second <- offset
    assign(key, first + second)
    list(first, second, offset, get("n", envir = e), exists("n", envir = child))
}
for (fn in list(edit, compiler::cmpfun(edit))) {
    stopifnot(identical(mtlapply(rep("offset", 12L), fn),
                        rep(list(fn("offset")), 12L)))
}
stopifnot(identical(wait(background(assign("add", 1L, envir = scope))), 1L),
          identical(scope$add, 1L),
          identical(wait(background(assign("offset", 0L, envir = scope, inherits = TRUE))), 0L),
          identical(offset, 0L), !exists("offset", scope, inherits = FALSE),
          identical(wait(background(list2env(list(add = 9L), envir = scope))), scope))
offset <- 40L
stopifnot(is.null(wait(background(rm(list = "add", envir = scope)))),
          !exists("add", scope, inherits = FALSE))
scope$add <- 9L
stopifnot(identical(scope$add, 9L), identical(offset, 40L), !called)

# Metadata is observable without reading the binding or acquiring a
# writable location. All operations on locks require a private target.
lockBinding("later", scope)
state <- function(e) c(environmentIsLocked(e), bindingIsLocked("later", e),
                       bindingIsActive("active", e), bindingIsLocked("+", baseenv()),
                       bindingIsActive("never_defined", baseenv()))
stopifnot(identical(wait(background(state, scope)), state(scope)), !called)

# A class does not make an ordinary environment a user database. Inspect
# the frame without reading the active binding or forcing the promise.
metadata <- function(e) {
    list(state(e), exists("active", e, inherits = FALSE),
         exists("later", e, inherits = FALSE), exists("absent", e, inherits = FALSE),
         isS4(e), parent.env(e), class(e), length(e), e[["add"]])
}
class(scope) <- "records"
for (fn in list(metadata, compiler::cmpfun(metadata))) {
    inputs <- rep(list(scope), 12L)
    expected <- lapply(inputs, fn)
    stopifnot(identical(mtlapply(inputs, fn), expected))
    before <- thread_info()$session_requests
    stopifnot(identical(mtlapply(inputs, fn), expected),
              thread_info()$session_requests == before, !called)
}
class(scope) <- NULL
for (job in list(background(lockBinding("add", scope)),
                 background(unlockBinding("later", scope)),
                 background(lockEnvironment(scope)),
                 background(makeActiveBinding("read", identity, scope)),
                 background(delayedAssign("other", 8L, assign.env = scope)))) {
    problem <- tryCatch(wait(job), error = identity)
    stopifnot(inherits(problem, "thread_error"),
              grepl("shared environment", conditionMessage(problem)))
}
stopifnot(!environmentIsLocked(scope), !bindingIsLocked("add", scope),
          bindingIsLocked("later", scope), !called, !exists("read", scope, inherits = FALSE))

# Listing names never reads the values. Sorting a shared list of names
# must leave the order of an earlier unsorted result unchanged.
inventory <- function(e) {
    unsorted <- ls(e, all.names = TRUE, sorted = FALSE)
    local <- new.env(parent = emptyenv())
    local$visible <- 1L
    local$.hidden <- NULL
    list(unsorted, ls(e), ls(e, all.names = TRUE),
         objects(envir = e, pattern = "^a"),
         ls(e, all.names = TRUE, sorted = FALSE),
         ls(local), ls(local, all.names = TRUE), ls())
}
frame <- new.env(hash = FALSE, parent = emptyenv())
frame$a <- 42L
frame$.hidden <- NULL
delayedAssign("later", {called <<- TRUE; 1L}, assign.env = frame)
makeActiveBinding("active", function() {called <<- TRUE; 2L}, frame)
for (fn in list(inventory, compiler::cmpfun(inventory))) {
    expected <- fn(frame)
    stopifnot(!identical(expected[[1L]], expected[[3L]]),
              identical(wait(background(fn, frame)), expected), !called)
}

# Active reads, active writes and delayed evaluation run on the worker.
# The published frame retains its bindings, locks and captured state.
make <- function(initial) {
    n <- initial
    e <- new.env(parent = emptyenv())
    makeActiveBinding("count", function(value) {
        if (!missing(value)) n <<- value
        n
    }, e)
    delayedAssign("saved", e$count, assign.env = e)
    e$count <- e$count + 1L
    lockBinding("count", e)
    unlockBinding("count", e)
    e$first <- e$saved
    e$count <- 42L
    lockEnvironment(e, bindings = TRUE)
    list(e, e$saved, e$count, environmentIsLocked(e), bindingIsActive("count", e),
         bindingIsLocked("count", e), activeBindingFunction("count", e)())
}
results <- mtlapply(1:12, make)
invisible(gc())
for (i in 1:12) {
    e <- results[[i]][[1L]]
    stopifnot(identical(results[[i]][-1L], make(i)[-1L]),
              e$saved == i + 1L, e$count == 42L, e$first == e$saved,
              environmentIsLocked(e), bindingIsLocked("count", e))
}

# eapply takes the values before calling FUN. A change to the original
# frame in FUN must leave those values paired with their original names.
rename <- function() {
    frame <- new.env(hash = FALSE, parent = emptyenv())
    frame$a <- 1L
    frame$b <- 2L
    eapply(frame, function(x) {
        if (x == 2L) {
            rm(a, envir = frame)
            frame$c <- 3L
        }
        x
    })
}
for (fn in list(rename, compiler::cmpfun(rename))) {
    expected <- list(b = 2L, a = 1L)
    stopifnot(identical(fn(), expected), identical(wait(background(fn)), expected))
}

# Shared frames can contain references, hidden names and NULL. Default
# enumeration must skip hidden bindings before trying to read them.
enumerate <- function(x) {
    list(eapply(x, identity), eapply(x, list, tag = 1L, USE.NAMES = FALSE),
         eapply(x, identity, all.names = TRUE),
         as.list(x), as.list(x, all.names = TRUE, sorted = TRUE))
}
for (hash in c(FALSE, TRUE)) {
    frame <- new.env(hash = hash, parent = emptyenv())
    stopifnot(identical(wait(background(enumerate, frame)), enumerate(frame)))
    frame$z <- scope
    frame$.private <- 7L
    frame$a <- NULL
    frame$b <- 1:4
    for (fn in list(enumerate, compiler::cmpfun(enumerate))) {
        expected <- fn(frame)
        jobs <- lapply(1:6, function(i) background(fn, frame))
        invisible(gc())
        for (job in jobs) stopifnot(identical(wait(job), expected))
    }
}
for (kind in c("active", "promise")) {
    frame <- new.env(parent = emptyenv())
    frame$a <- 1L
    if (kind == "active")
        makeActiveBinding(".hidden", function() {called <<- TRUE; 2L}, frame)
    else delayedAssign(".hidden", {called <<- TRUE; 2L}, assign.env = frame)
    stopifnot(identical(wait(background(eapply(frame, identity))), list(a = 1L)),
              identical(wait(background(as.list(frame))), list(a = 1L)))
    # An earlier missing name must reach its callback before any
    # attempt to read the active binding or promise.
    job <- background(mget(c("absent", ".hidden"), frame,
                           ifnotfound = list(function(name) stop(name))))
    problem <- tryCatch(wait(job), error = identity)
    stopifnot(inherits(problem, "thread_error"), !called,
              identical(conditionMessage(problem), "absent"))
    job <- background(mget(c("none", "absent", ".hidden"), frame,
                           ifnotfound = list(NULL, function(key) stop(key), 0L)))
    problem <- tryCatch(wait(job), error = identity)
    stopifnot(inherits(problem, "thread_error"), !called,
              identical(conditionMessage(problem), "absent"))
    for (job in list(background(eapply(frame, identity, all.names = TRUE)),
                     background(as.list(frame, all.names = TRUE)),
                     background(mget(c("a", ".hidden"), frame)))) {
        result <- tryCatch(wait(job), error = identity)
        if (kind == "active")
            stopifnot(inherits(result, "thread_error"), !called,
                      grepl(kind, conditionMessage(result), fixed = TRUE))
        else stopifnot(called, identical(result$.hidden, 2L), identical(result$a, 1L))
    }
    called <- FALSE
}

# Reuse a private key vector after changing it. Keep duplicate names,
# NULL values and the position of each missing-value callback.
frame <- list2env(list(a = 42L, b = NULL, ref = scope), parent = emptyenv())
select <- function(e) {
    keys <- c("ref", "a", "b", "ref")
    first <- mget(keys, e)
    keys[2L] <- "b"
    second <- mget(keys, e)
    seen <- character()
    absent <- function(key) {
        seen <<- c(seen, key)
        length(seen)
    }
    mixed <- mget(c("a", "missing", "b", "other", "ref"), e,
                  ifnotfound = list(absent))
    list(first, second, mixed, seen)
}
for (fn in list(select, compiler::cmpfun(select)))
    stopifnot(identical(wait(background(fn, frame)), fn(frame)))

# Reading a whole frame should hand over the selected values together.
# Doubling its size needs no more requests for the frame or separate
# roots, even when a missing-key callback precedes the selected bindings.
invisible(compiler::enableJIT(0L))
read_group <- function(e) {
    list(mget(c("a", "b", "ref", "a"), e), as.list(e), eapply(e, identity))
}
for (fn in list(read_group, compiler::cmpfun(read_group))) {
    expected <- fn(frame)
    stopifnot(identical(wait(background(fn, frame)), expected))
    job <- background(fn, frame)
    while (!resolved(job)) thread_poll()
    stopifnot(identical(wait(job), expected),
              thread_info(job)[["session_requests"]] == 0)
}

# Removing the original binding must not collect an element already
# returned by a grouped read. Use a lookup count to reach the gate.
release_group <- TRUE
hold_group <- function(e) {
    saved <- mget(c("item", "other"), e)[[1L]]
    while (!release_group) {}
    saved
}
held_frame <- list2env(list(item = NULL, other = NULL),
                       parent = emptyenv())
control <- background(hold_group, held_frame)
stopifnot(is.null(wait(control)))
control_lookups <- thread_info(control)[["lookups"]]
for (i in 1:12) {
    held_frame$item <- list(id = i, data = rep.int(i, 16384L))
    release_group <- FALSE
    job <- background(hold_group, held_frame)
    while (!resolved(job) && thread_info(job)[["lookups"]] <= control_lookups)
        thread_poll()
    stopifnot(!resolved(job))
    rm(item, envir = held_frame)
    invisible(gc())
    release_group <- TRUE
    stopifnot(identical(wait(job), list(id = i, data = rep.int(i, 16384L))),
              thread_info(job)[["session_requests"]] == 0)
}

frame_cost <- function(fn, n) {
    values <- setNames(as.list(seq_len(n)), paste0("key", seq_len(n)))
    frame <- list2env(values, parent = emptyenv())
    job <- background(fn, frame)
    stopifnot(identical(wait(job), fn(frame)))
    thread_info(job)[c("requests", "session_requests")]
}
resume <- function(x) mget(c("none", ls(x, sorted = FALSE), "other"),
                           x, ifnotfound = list(identity))
for (fn in list(function(x) as.list(x),
                function(x) mget(ls(x, sorted = FALSE), x),
                function(x) mget(c("none", ls(x, sorted = FALSE), "none"),
                                 x, ifnotfound = list(NULL)),
                resume, compiler::cmpfun(resume)))
    stopifnot(identical(frame_cost(fn, 256L), frame_cost(fn, 512L)))
# eapply evaluates `[[` once per element after reading the frame.
each <- function(x) eapply(x, identity)
stopifnot(identical(frame_cost(each, 512L) - frame_cost(each, 256L),
                    c(requests = 256, session_requests = 0)))
cat("Dynamic lookup, private frame changes and environment mapping passed\n")
