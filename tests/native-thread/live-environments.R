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
cat("Dynamic lookup, existence checks and private frame changes passed\n")
