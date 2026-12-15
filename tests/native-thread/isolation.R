options(threads = 1L, warn = 2)
# The same interpreter executes each job. Namespace metadata and nested
# bootstrap environments are reachable through ordinary R code.
attempt <- function() {
    registry <- stats:::.__NAMESPACE__.$exports
    registry$sd <- quote(median)
    TRUE
}
for (fn in list(attempt, compiler::cmpfun(attempt))) {
    err <- tryCatch(wait(background(fn())), error = identity)
    stopifnot(inherits(err, "error"), grepl("locked", conditionMessage(err)),
              identical(wait(background(stats::sd(1:12))), sd(1:12)))
}
stopifnot(isTRUE(wait(background({
    environmentIsLocked(stats:::.__NAMESPACE__.) &&
        environmentIsLocked(stats:::.__NAMESPACE__.$lazydata) &&
        environmentIsLocked(utils:::.__NAMESPACE__.$exports) &&
        environmentIsLocked(graphics:::.__NAMESPACE__.$exports)
}))))
# Worker-created frames are still mutable. Resolving a delayed base S3
# method from a locked table must work on a cold interpreter.
stopifnot(identical(wait(background({
    e <- new.env(parent = emptyenv())
    assign("v", 4L, envir = e)
    e$v <- get("v", envir = e) + 3L
    local <- get0("v", envir = e)
    get("local")
})), 7L))
x <- data.frame(x = c(1, 3, NA), y = 2:4)
stopifnot(identical(wait(background(x[1:2, ])), x[1:2, ]))
cat("Frozen bootstrap environments and mutable private state passed\n")
