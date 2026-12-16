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
    stopifnot(identical(wait(job), 327680), thread_info(job)[["direct"]] == 1,
              thread_info(job)[["bytecode"]] == 1)
}
stopifnot(thread_info(plain)[["bytecode"]] == 0,
          identical(compiled(131072L, 2.5), wait(jobs[[1L]])))

# The translated instructions and live operands must survive private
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

# The session owns active bindings and writes to shared environments.
called <- FALSE
makeActiveBinding("forbidden", function() called <<- TRUE, globalenv())
access <- compile(function() forbidden)
write <- compile(function() weight <<- 42L)
native <- compile(function() .Call("unsupported"))
for (fun in list(access, write, native)) {
    problem <- tryCatch(wait(background(fun)), error = identity)
    stopifnot(inherits(problem, "thread_error"))
}
stopifnot(!called, identical(weight, 2.5))

# A compiled back edge must still service cancellation and refresh reads.
gate <- FALSE
spin <- compile(function() { while (!gate) {} })
job <- background(spin)
while (!resolved(job) && thread_info(job)[["lookups"]] < 2) thread_poll()
stopifnot(cancel(job), inherits(tryCatch(wait(job), error = identity), "thread_cancelled"),
          thread_info(job)[["bytecode"]] == 1)
cat("Compiled direct evaluation, lexical reads, isolation and cancellation passed\n")
