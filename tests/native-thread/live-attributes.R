options(threads = 3L, warn = 2)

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

# Updating the shared class cache acquires the session, including removal.
cache <- .Primitive(".cache_class")
key <- "ThreadAttributeExample"
job <- background(cache, key, c(key, "item"))
stopifnot(identical(wait(job), c(key, "item")),
          thread_info(job)[["exclusive"]] == 1,
          is.null(wait(background(cache, key, NULL))))
# Compiled slot replacement uses the same S4 checks as the caller.
mutate_slots <- function(x) { x@foo <- 1L; x }
err <- tryCatch(wait(background(compiler::cmpfun(mutate_slots), 9L)), error = identity)
stopifnot(inherits(err, "thread_error"),
          identical(conditionMessage(err), tryCatch(mutate_slots(9L), error = conditionMessage)))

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

# A native routine can put the original names or metadata back on a
# borrowed vector. These calls have different return values in stock R.
library(threadpolicy)
named <- structure(list(a = 1L, b = 2L), units = list("days"))
shaped <- matrix(1:4, 2L, dimnames = list(c("x", "y"), NULL))
for (policy in c("auto", "concurrent")) {
    options(threads.native = policy)
    apply_attr <- function(x, key, value)
        wait(background(native_set_attribute, x, key, value))
    stopifnot(identical(apply_attr(named, quote(names), names(named)), named),
              identical(apply_attr(named, quote(units), attr(named, "units")), list("days")))
    # Reassigning the same dimensions would still remove dimnames.
    reject <- function(x, key, value) {
        error <- tryCatch(apply_attr(x, key, value), error = identity)
        stopifnot(inherits(error, "error"),
                  grepl("cannot change attributes of a shared object",
                        conditionMessage(error), fixed = TRUE))
    }
    reject(shaped, quote(dim), dim(shaped))
    reject(named, quote(names), c("b", "a"))
    reject(named, quote(units), NULL)
    reject(named, quote(label), 1L)
    stopifnot(identical(rownames(shaped), c("x", "y")),
              identical(named, structure(list(a = 1L, b = 2L), units = list("days"))))
}
cat("Attribute lookup, reshaping and isolated replacement passed\n")
