options(threads = 3L, warn = 2)
invisible(compiler::enableJIT(0))
compile <- compiler::cmpfun

# Check the evaluator as well as the answer. The expression stored in a
# compiled closure gives the same answer when evaluated without bytecode.
add <- function(n, weight) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    total
}
compiled <- compile(add)
plain <- background(add, 1000L, 2.5)
jobs <- lapply(1:3, function(i) background(compiled, 131072L, 2.5))
stopifnot(identical(wait(plain), 2500))
invisible(gc())
for (job in jobs) {
    stopifnot(identical(wait(job), 327680), thread_info(job)[["bytecode"]] == 1)
}
stopifnot(thread_info(plain)[["bytecode"]] == 0,
          identical(compiled(131072L, 2.5), wait(jobs[[1L]])))

# A break inside a lazy argument needs a loop context in the bytecode.
# The worker should run the same compiled body, even on the non-jump path.
loop <- compile(function(x) {
    for (i in x) if (i < 0L) identity(break)
    i
})
for (x in list(1:4, 2:-3)) {
    job <- background(loop, x)
    stopifnot(identical(wait(job), loop(x)), thread_info(job)[["bytecode"]] > 0)
}

math <- compile(function(x) list(floor(x), ceiling(x), sin(x), lgamma(x)))
inputs <- list(2.5, NA_real_, NaN, c(a = 0.25, b = 0.75))
jobs <- lapply(inputs, function(x) background(math, x))
for (i in seq_along(inputs)) {
    job <- jobs[[i]]
    stopifnot(identical(wait(job), math(inputs[[i]])),
              thread_info(job)[["bytecode"]] == 1L)
}

branch <- compile(function(x, flag) {
    if ((is.null(x) || is.character(x)) && flag)
        switch(x, a = 1L, b = 2L, 3L)
    else if (is.integer(x) || is.double(x)) 4L
    else 5L
})
for (x in list("a", "x", 3L, 1.5, TRUE)) {
    job <- background(branch, x, TRUE)
    stopifnot(identical(wait(job), branch(x, TRUE)),
              thread_info(job)[["bytecode"]] == 1L)
}
short <- compile(function(x) list(x && FALSE, x || TRUE,
                                   FALSE && stop("unused"), TRUE || stop("unused")))
for (x in list(TRUE, FALSE, NA, 1L)) {
    job <- background(short, x)
    stopifnot(identical(wait(job), short(x)), thread_info(job)[["bytecode"]] == 1L)
}

# The shared instructions and live operands must survive private
# collections. A shared constant vector must stay unchanged.
grow <- compile(function(x, n = 40L) {
    total <- x
    for (i in seq_len(n)) total <- total + 1
    total
})
input <- rep(1.25, 65536L)
jobs <- lapply(1:3, function(i) background(grow, input))
invisible(gc())
for (job in jobs)
    stopifnot(identical(wait(job), input + 40), thread_info(job)[["bytecode"]] == 1,
              thread_info(job)[["collections"]] > 0)
stopifnot(identical(input, rep(1.25, 65536L)))

# Scalar indexing is common on the innermost path of an R loop. Exercise
# the compiled opcodes on both new lists and values in a shared list.
take <- compile(function(x, n) {
    total <- 0
    for (i in seq_len(n)) {
        z <- list(i, x[[1L]])
        total <- total + z[[1L]] + z[[2L]][i]
    }
    total
})
values <- list(1:32768)
jobs <- lapply(1:3, function(i) background(take, values, 32768L))
invisible(gc())
for (job in jobs)
    stopifnot(identical(wait(job), take(values, 32768L)),
              thread_info(job)[["bytecode"]] == 1,
              thread_info(job)[["collections"]] > 0)

pick <- compile(function(x, d, a, e) {
    list(x$name, x[2L], x[[1L]], d[2L, 1L], d[[2L, 2L]],
         d[, 2L, drop = FALSE], a[1L, 2L, 2L], a[[2L, 1L, 1L]],
         e$item, e[["item"]])
})
x <- list(name = as.raw(1:4), value = 2L)
d <- matrix(1:6, nrow = 2L)
a <- array(1:8, c(2L, 2L, 2L))
e <- new.env(parent = emptyenv())
e$item <- 15L
job <- background(pick, x, d, a, e)
stopifnot(identical(wait(job), pick(x, d, a, e)), thread_info(job)[["bytecode"]] == 1)
index <- compile(function(x, i, ...) list(x[i, ], x[, ..1]))
job <- background(index, d, i = 1L, 2L)
stopifnot(identical(wait(job), index(d, i = 1L, 2L)), thread_info(job)[["bytecode"]] == 1)

`[.adjust` <- function(x, i) i + 10L
`[[.adjust` <- function(x, i) i + 20L
`$.adjust` <- function(x, name) 30L
dispatch <- compile(function(x) list(x[1L], x[[2L]], x$value))
obj <- structure(1:3, class = "adjust")
job <- background(dispatch, obj)
stopifnot(identical(wait(job), dispatch(obj)), thread_info(job)[["bytecode"]] > 0)

# Each invocation can call a nested compiled body repeatedly. Named
# arguments stay lazy, including the rejected primitive in the unused one.
step <- compile(function(weight, unused) weight + 1)
outer <- compile(function(n) {
    total <- 0
    for (i in seq_len(n))
        total <- step(unused = .Call("never"), weight = total)
    total
})
job <- background(outer, 12000L)
invisible(gc())
stopifnot(identical(wait(job), 12000), thread_info(job)[["bytecode"]] > 12000,
          thread_info(job)[["collections"]] > 0)

with_dots <- compile(function(x, ...) {
    inner <- function(y, ...) list(y, ..1, ...)
    inner(x + 1L, ...)
})
job <- background(with_dots, 41L, name = 12L)
stopifnot(identical(wait(job), list(42L, 12L, name = 12L)),
          thread_info(job)[["bytecode"]] >= 2)

# An indirect primitive call and a compiled .Internal still go through
# the worker gate. An error does not trigger re-execution on the session.
indirect <- compile(function(fun) fun("unsupported"))
settings <- compile(function() .Internal(options(worker_option = 123L)))
job <- background(indirect, .Call)
stopifnot(inherits(tryCatch(wait(job), error = identity), "thread_error"),
          thread_info(job)[["bytecode"]] > 0)
job <- background(settings)
stopifnot(identical(withVisible(wait(job)), withVisible(invisible(list(worker_option = NULL)))),
          identical(getOption("worker_option"), 123L), thread_info(job)[["bytecode"]] > 0)

# Private binding cells can shadow names in the actual enclosing environment.
weight <- 2.5
read <- compile(function(n) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    weight <- total
    weight + 1
})
job <- background(read, 4096L)
stopifnot(identical(wait(job), 10241), thread_info(job)[["bytecode"]] == 1,
          identical(weight, 2.5))

# A compiled superassignment updates a shared binding without a callback.
called <- FALSE
makeActiveBinding("forbidden", function() called <<- TRUE, globalenv())
access <- compile(function() forbidden)
write <- compile(function() weight <<- 42L)
native <- compile(function() .Call("unsupported"))
for (fun in list(access, native)) {
    problem <- tryCatch(wait(background(fun)), error = identity)
    stopifnot(inherits(problem, "thread_error"))
}
stopifnot(!called, identical(weight, 2.5))
job <- background(write)
stopifnot(identical(wait(job), 42L), identical(weight, 42L),
          thread_info(job)[["bytecode"]] == 1L)
weight <- 2.5

# Do not look up the same missing name twice for one GETVAR. The caller
# could have created a binding by the time the second request arrives.
absent <- function() absent_worker_value
for (fn in list(absent, compile(absent))) {
    job <- background(fn)
    err <- tryCatch(wait(job), thread_error = identity)
    stopifnot(inherits(err, "thread_error"), grepl("absent_worker_value", err$message),
              thread_info(job)[["lookups"]] == 1)
}

# A compiled back edge must still service cancellation and refresh reads.
gate <- FALSE
spin <- compile(function() { while (!gate) {} })
job <- background(spin)
while (!resolved(job) && thread_info(job)[["lookups"]] < 2) thread_poll()
stopifnot(cancel(job), inherits(tryCatch(wait(job), error = identity), "thread_cancelled"),
          thread_info(job)[["bytecode"]] == 1)
cat("Compiled direct evaluation, lexical reads, isolation and cancellation passed\n")
