options(threads = 2L, warn = 2)
x <- c(1:4, 12:15, 30:40)
z <- rep(as.double(x), 1000)
# This is the first reference to the attached lazy binding.
stopifnot(identical(wait(background(sd(x))), sd(x)))
compute <- function(x) {
    list(stats::median(x), stats::sd(x), stats::var(x),
         stats::cov(x, x + 1), stats::cor(x, x * 2),
         stats::dnorm(x), stats::pnorm(x), stats::qnorm(c(.1, .9)))
}
stopifnot(identical(wait(background(compute(x))), compute(x)))
compiled <- compiler::cmpfun(compute)
stopifnot(identical(wait(background(compiled(x))), compute(x)))
# An attached function and an explicit function value must resolve into
# the worker's namespace, never call through the main interpreter's DLL.
stopifnot(identical(wait(background(sd(z))), sd(z)),
          identical(mtlapply(list(x, z), stats::sd), lapply(list(x, z), stats::sd)))
f <- background(stats::dnorm(z))
g <- background(stats::pnorm(z))
stopifnot(identical(wait(f), stats::dnorm(z)), identical(wait(g), stats::pnorm(z)),
          thread_info(f)[["input_shared_bytes"]] >= 8 * length(z),
          thread_info(f)[["result_shared_bytes"]] == 8 * length(z))

# Neither an unaudited routine nor the wrong arity is callable, including
# through the bytecode evaluator's direct DOTCALL opcode.
for (bad in list(function() stats::rnorm(10),
                 function() stats::fft(1:10),
                 function() .Call(stats:::C_dnorm, 1),
                 function() .Call("notRegistered", 1))) {
    err <- try(wait(background(bad())), silent = TRUE)
    stopifnot(inherits(err, "try-error"))
    bad <- compiler::cmpfun(bad)
    err <- try(wait(background(bad())), silent = TRUE)
    stopifnot(inherits(err, "try-error"))
}
stopifnot(identical(wait(background(42L)), 42L))
cat("Worker-local stats namespace, native calls and rejection policy passed\n")
