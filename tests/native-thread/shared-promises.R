options(threads = 3L, warn = 2)

# A factory can return a closure without touching an argument. The first
# call forces it in its original environment. Subsequent calls just read.
factory <- function(f) function(i) f(i)
for (compile in list(identity, compiler::cmpfun)) {
    calls <- 0L
    use <- compile(factory({
        calls <<- calls + 1L
        gc()
        function(i) i + 1L
    }))
    stopifnot(calls == 0L,
              identical(mtlapply(1:12, use), as.list(2:13)), calls == 1L)
    job <- background(use, 42L)
    stopifnot(identical(wait(job), 43L), thread_info(job)[["exclusive"]] == 0)
}

# A function lookup can encounter a non-function promise before the
# actual function. It must continue searching after the first force.
outer <- function() {
    delayedAssign("sum", 7L)
    function() sum(sum, 1L)
}
run <- outer()
stopifnot(identical(wait(background(run())), 8L))

# Reading a group must preserve evaluation order across a missing-value
# callback, a delayed binding, and a binding changed by that promise.
for (hash in c(TRUE, FALSE)) {
    e <- new.env(hash = hash)
    e$last <- 0L
    delayedAssign("first", { e$last <- 42L; 1L }, assign.env = e)
    log <- new.env()
    log$count <- 0L
    miss <- function(name) { log$count <- log$count + 1L; -1L }
    read <- function() mget(c("absent", "first", "last"), e, ifnotfound = list(miss))
    stopifnot(identical(wait(background(read())), list(absent = -1L, first = 1L, last = 42L)),
              log$count == 1L)
    delayedAssign("more", { gc(); 2L }, assign.env = e)
    stopifnot(identical(wait(background(as.list(e))), as.list(e)))
}

# Errors unwind the same promise stack as in a foreground call. A later
# retry observes the interrupted evaluation and can complete it.
attempts <- 0L
delayedAssign("later", {
    attempts <- attempts + 1L
    if (attempts == 1L) stop("first attempt")
    12L
})
err <- tryCatch(wait(background(later)), error = identity)
stopifnot(inherits(err, "thread_error"), identical(conditionMessage(err), "first attempt"),
          identical(suppressWarnings(later), 12L), attempts == 2L)
cat("Shared argument promises, grouped reads and unwind passed\n")
