options(threads = 3L, warn = 2)

# Both map inputs reach the force before a new future exists. The
# caller can wait on that future even when both workers ask for y.
options(threads = 2L)
for (compile in list(identity, compiler::cmpfun)) {
    problem <- errorCondition("failed argument", class = "dot_error")
    catch <- compile(function(i, y) tryCatch(y, dot_error = identity))
    stopifnot(identical(mtlapply(1L, catch, y = stop(problem)),
                        lapply(1L, catch, y = stop(problem))))

    gate <- new.env(parent = emptyenv())
    gate$one <- gate$two <- FALSE
    read <- compile(function(i, y) {
        if (i == 1L) gate$one <- TRUE else gate$two <- TRUE
        while (!gate$one || !gate$two) {}
        list(i, y, y)
    })
    count <- 0L
    value <- new.env(parent = emptyenv())
    answer <- mtlapply(1:2, read, y = {
        stopifnot(gate$one, gate$two, thread_info()$pending == 1L)
        count <- count + 1L
        wait(background({ invisible(gc()); value }))
    })
    stopifnot(count == 1L, identical(answer, list(list(1L, value, value),
                                                 list(2L, value, value))))

    # Submitting a child shares FUN's frame, including the promise
    # forwarding y. Its first use must still release this runner's slot.
    after_child <- compile(function(i, y) {
        child <- background(i + 1L)
        c(wait(child), y)
    })
    grouped <- compile(function(i, ...) {
        read <- function(y) {
            j <- wait(background(i + 1L))
            unname(unlist(mget(c("j", "y"), environment())))
        }
        read(...)
    })
    for (fun in list(after_child, grouped)) {
        count <- 0L
        answer <- mtlapply(1:4, fun, y = {
            count <- count + 1L
            wait(background(42L))
        })
        stopifnot(count == 1L, identical(answer, lapply(2:5, c, 42L)))
    }
}
options(threads = 3L)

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
