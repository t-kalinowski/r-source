options(threads = 2L, warn = 2)
read <- function(i) {
    env <- new.env(parent = emptyenv())
    env$long <- c(i, i)
    env[["café"]] <- "coffee"
    delayedAssign("value", env$long[1L] + 1L, assign.env = env)
    count <- 0L
    makeActiveBinding("read", function() {
        count <<- count + 1L
        count
    }, env)
    copy <- env$long
    copy[1L] <- -1L
    list(env$long, env$lo, env$`café`, env$value, env$read, env$read, count)
}
expected <- list(c(4L, 4L), NULL, "coffee", 5L, 1L, 2L, 2L)
for (fun in list(read, compiler::cmpfun(read))) {
    stopifnot(identical(fun(4L), expected))
    if (exists("background", baseenv()))
        stopifnot(identical(wait(background(fun(4L))), expected))
}
cat("Environment members, lazy and active bindings and copy-on-modify passed\n")
