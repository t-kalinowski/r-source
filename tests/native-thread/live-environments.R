options(threads = 3L, threads.direct = TRUE, warn = 2)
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
# or forcing a shared user promise. Reading either remains prohibited.
called <- FALSE
delayedAssign("later", { called <<- TRUE; 9L }, assign.env = scope)
makeActiveBinding("active", function() { called <<- TRUE; 11L }, scope)
for (key in c("later", "active")) {
    stopifnot(isTRUE(wait(background(exists(key, envir = scope)))))
    problem <- tryCatch(wait(background(get(key, envir = scope))), error = identity)
    stopifnot(inherits(problem, "thread_error"), !called)
}

# Mutating local frames is ordinary R. Removing a local binding exposes
# its lexical parent. Rebinding it must invalidate the earlier lookup.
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
for (job in list(background(assign("add", 1L, envir = scope)),
                 background(assign("offset", 0L, inherits = TRUE)),
                 background(rm(list = "add", envir = scope)),
                 background(list2env(list(add = 0L), envir = scope)))) {
    problem <- tryCatch(wait(job), error = identity)
    stopifnot(inherits(problem, "thread_error"),
              grepl("shared environment", conditionMessage(problem)))
}
stopifnot(identical(scope$add, 9L), identical(offset, 40L), !called,
          thread_info()$snapshot_workers == 0L)

# Metadata is observable without reading the binding or acquiring a
# writable location. All operations on locks require a private target.
lockBinding("later", scope)
state <- function(e) c(environmentIsLocked(e), bindingIsLocked("later", e),
                       bindingIsActive("active", e), bindingIsLocked("+", baseenv()),
                       bindingIsActive("never_defined", baseenv()))
stopifnot(identical(wait(background(state, scope)), state(scope)), !called)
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
cat("Dynamic lookup, existence checks and private frame changes passed\n")
