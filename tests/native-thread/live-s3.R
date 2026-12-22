options(threads = 3L, warn = 2)

# Start with a map, before serial dispatch has forced mean.default.
# A second map should resolve the registered method on the workers.
minutes <- faithful$waiting
resample <- function(i) {
    set.seed(i, "Mersenne-Twister")
    draw <- sample(minutes, replace = TRUE)
    mean(draw)
}
first <- mtlapply(1:200, resample)
before <- thread_info()$session_requests
second <- mtlapply(1:200, resample)
stopifnot(thread_info()$session_requests == before,
          identical(second, first), identical(second, lapply(1:200, resample)))

# Dispatch from a nested closure walks the enclosing session frame to
# find the top environment. It should be as local as top-level dispatch.
score_draws <- function(statistic) {
    force(statistic)
    mtlapply(1:30, function(i) statistic(c(i, i + 1L)))
}
expected <- score_draws(mean.default)
stopifnot(identical(score_draws(mean), expected))
before <- thread_info()$session_requests
stopifnot(identical(score_draws(mean), expected),
          thread_info()$session_requests == before)

label <- function(x) UseMethod("label")
label.item <- function(x) list(.Generic, .Method, .Class, x$value)
label.numeric <- function(x) "number"
label.default <- function(x) "other"
item <- structure(list(value = 7L), class = c("child", "item"))
items <- rep(list(item, 17L, TRUE, "hello", matrix(1:4, 2)), 8L)
stopifnot(identical(mtlapply(items, label), lapply(items, label)))

# NextMethod must see the changed formal in the current method, as
# well as named additions and the original unevaluated dots.
score <- function(x, scale = 1L, ...) UseMethod("score")
score.child <- function(x, scale, ...) {
    scale <- scale + 1L
    NextMethod(extra = 4L)
}
score.item <- function(x, scale, extra, ...) {
    list(x$value * scale + extra, .Generic, .Method, .Class, NextMethod())
}
score.default <- function(x, ...) unclass(x)
chain <- function(x) score(x, 2L, ignored = stop("unused"))
for (fn in list(chain, compiler::cmpfun(chain)))
    stopifnot(identical(mtlapply(rep(list(item), 12L), fn),
                        rep(list(fn(item)), 12L)))
stopifnot(identical(class(item), c("child", "item")))

# The final step can be the primitive itself.
`[.sample` <- function(x, ...) NextMethod()
y <- structure(11:16, class = "sample")
f <- factor(c("red", NA, "blue", "red"))
stopifnot(identical(wait(background(y[c(4L, 1L)])), y[c(4L, 1L)]),
          identical(wait(background(as.character, f)), as.character(f)),
          identical(wait(background(unclass, f)), unclass(f)), is.factor(f),
          identical(wait(background(.Primitive("sum"))), sum))
old <- getOption("digits")
job <- background(.Primitive(".Internal")(options(digits = 3L)))
stopifnot(identical(wait(job), list(digits = old)), identical(getOption("digits"), 3L))
options(digits = old)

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

# While the caller polls, dispatch and ordinary reads inside a method
# on a shared environment should still finish entirely on the worker.
describe.draws <- function(x) {
    list(mean(x[["values"]]), length(x), attr(x, "unit"), getOption("digits"))
}
draws <- structure(new.env(parent = emptyenv()), class = "draws", unit = "min")
draws$values <- minutes
for (fn in list(describe, compiler::cmpfun(describe))) {
    expected <- fn(draws)
    stopifnot(identical(wait(background(fn, draws)), expected))
    job <- background(fn, draws)
    while (!resolved(job)) thread_poll()
    stopifnot(identical(wait(job), expected),
              thread_info(job)[["session_requests"]] == 0)
}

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

# A registered method may forward to a different name outside the
# generic's namespace. Registration gives permission to follow the
# binding, never to execute arbitrary code in the caller.
home <- new.env(parent = baseenv())
home$describe <- function(object, ...) unclass(object) + 1L
registerS3method("summary", "live", "describe", envir = home)
sample <- structure(41L, class = "live")
jobs <- lapply(1:3, function(i) background(summary, sample))
stopifnot(identical(lapply(jobs, wait), rep(list(42L), 3L)))
samples <- rep(list(sample), 24L)
stopifnot(identical(mtlapply(samples, summary), rep(list(42L), 24L)))
home$describe <- function(object, ...) unclass(object) + 2L
before <- thread_info()$session_requests
stopifnot(identical(mtlapply(samples, summary), rep(list(43L), 24L)),
          thread_info()$session_requests == before)
delayedAssign("describe", {
    called <<- TRUE
    identity
}, assign.env = home)
failure <- tryCatch(wait(background(summary, sample)), error = conditionMessage)
stopifnot(grepl("cannot force shared promise", failure, fixed = TRUE), !called)
rm(describe, envir = home)
makeActiveBinding("describe", function() { called <<- TRUE; identity }, home)
failure <- tryCatch(wait(background(summary, sample)), error = conditionMessage)
stopifnot(grepl("active binding", failure, fixed = TRUE), !called)
rm(summary.live, envir = table)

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
