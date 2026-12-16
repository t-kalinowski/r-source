options(threads.direct = TRUE, threads = 3L, warn = 2)

# Repeatedly change the same argument in several workers. Both the
# payload and nested attributes remain owned by the session.
values <- structure(1:6, label = list(unit = "hours"))
labels <- list(row = letters[1:2], col = LETTERS[1:3])
reshape <- function(x) {
    attr(x, "label")$unit <- "days"
    names(x) <- letters[1:6]
    named <- x
    dim(x) <- c(2L, 3L)
    dimnames(x) <- labels
    class(x) <- "sample"
    result <- list(named, x, dim(x), dimnames(x), class(x), oldClass(x),
                   attr(x, "lab"), attr(x, "lab", exact = TRUE))
    oldClass(x) <- NULL
    dimnames(x) <- NULL
    dim(x) <- NULL
    attr(x, "label") <- NULL
    list(result, x)
}
for (fun in list(reshape, compiler::cmpfun(reshape))) {
    xs <- rep(list(values), 9L)
    stopifnot(identical(mtlapply(xs, fun), lapply(xs, fun)),
              identical(values, structure(1:6, label = list(unit = "hours"))))
}

# The attributes of a reference object can change in place, including
# between comparing a name and returning the corresponding value.
e <- new.env()
attr(e, "metadata") <- 1L
read <- function(e) list(attr(e, "meta"), attr(e, "meta", exact = TRUE),
                          attr(which = "metadata", x = e), names(e))
stopifnot(identical(wait(background(read, e)), read(e)))
mutate <- function(x) { attr(x, "metadata") <- 9L; x }
change_class <- function(x) { class(x) <- "other"; x }
for (target in list(e, background(identity, 1L))) {
    before <- attributes(target)
    for (fun in list(mutate, change_class)) {
        problem <- tryCatch(wait(background(fun, target)), error = identity)
        stopifnot(inherits(problem, "thread_error"), identical(attributes(target), before))
    }
}
done <- FALSE
observe <- function(e) {
    while (!done) {
        value <- attr(e, "meta")
        if (!is.null(value) && !is.integer(value)) stop("corrupt attribute")
    }
    TRUE
}
jobs <- lapply(1:3, function(i) background(observe, e))
while (any(vapply(jobs, function(job) !resolved(job) && thread_info(job)[["lookups"]] < 6, FALSE)))
    thread_poll()
for (i in 1:100) {
    attr(e, "metadata") <- NULL
    thread_poll()
    attr(e, "metadata") <- i
    attr(e, "metatype") <- i
    thread_poll()
    attr(e, "metatype") <- NULL
}
invisible(gc())
done <- TRUE
for (job in jobs) stopifnot(wait(job))
stopifnot(thread_info()$snapshot_workers == 0L)
cat("Attribute lookup, reshaping and isolated replacement passed\n")
