options(threads.direct = TRUE, threads = 3L, warn = 2)

label <- function(x) UseMethod("label")
label.item <- function(x) list(.Generic, .Method, .Class, x$value)
label.numeric <- function(x) "number"
label.default <- function(x) "other"
item <- structure(list(value = 7L), class = c("child", "item"))
items <- rep(list(item, 17L, TRUE, "hello", matrix(1:4, 2)), 8L)
stopifnot(identical(mtlapply(items, label), lapply(items, label)))

syntax <- list(quote(if (ok) x), quote(while (ok) x), quote(for (i in x) i),
               call("=", quote(x), 1), quote(x <- 1), quote((x)), quote({ x }), quote(f(x)))
stopifnot(identical(mtlapply(syntax, class), lapply(syntax, class)))

# One call site has a private method, another reads the session method.
private <- function(x) {
    label.item <- function(x) x$value + 1L
    label(x)
}
stopifnot(identical(wait(background(private, item)), 8L),
          identical(wait(background(label, item)), label(item)))

# A session frame between the generic and the global environment is
# neither a namespace nor an attached package.
describe <- local({
    describe <- function(x) UseMethod("describe")
    function(x) describe(x)
})
describe.item <- label.item
stopifnot(identical(wait(background(describe, item)), describe(item)))

# The generic and its caller have different lexical parents.
message <- function(c) list(class(c), conditionMessage(c), conditionCall(c))
condition <- errorCondition("missing", index = 3L, class = "missing_value",
                            call = quote(check(x)))
stopifnot(identical(wait(background(message, condition)), message(condition)))

# Being in the base method table does not authorize forcing a new promise.
table <- baseenv()$.__S3MethodsTable__.
called <- FALSE
delayedAssign("conditionMessage.custom", {
    called <<- TRUE
    function(c) "unexpected"
}, assign.env = table)
custom <- errorCondition("test", class = "custom")
failure <- tryCatch(wait(background(conditionMessage, custom)), error = conditionMessage)
stopifnot(grepl("cannot force shared promise", failure, fixed = TRUE), !called)
rm(conditionMessage.custom, envir = table)

# The parent link of a shared environment is mutable. Never cache a frame
# address while following the chain into session method lookup.
original <- new.env(parent = baseenv())
replacement <- new.env(parent = baseenv())
env <- new.env(parent = original)
parent <- function(e) parent.env(e)
stopifnot(identical(wait(background(parent, env)), original))
parent.env(env) <- replacement
stopifnot(identical(wait(background(parent, env)), replacement))
cat("Private and shared S3 methods, implicit classes and enclosing frames passed\n")
