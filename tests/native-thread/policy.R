options(threads = 1L, warn = 2)
library(threadpolicy)

# A jump caught within a native callback leaves the outer scope active.
# A jump past it restores the ordinary caller, including on.exit handlers.
nested <- function() {
    tryCatch(native_callback(function() stop("inner callback")), error = identity)
    tryCatch(background(1L), error = conditionMessage)
}
for (f in list(nested, compiler::cmpfun(nested))) {
    job <- native_callback(f)
    stopifnot(identical(wait(job), 1L),
              thread_info(job)[["input_shared_bytes"]] == 0)
    stopifnot(identical(wait(background(1L)), 1L))
}
callback_error <- function() {
    on.exit(stopifnot(identical(wait(background(6L)), 6L)))
    native_callback(function() stop("outer callback"))
}
stopifnot(grepl("outer callback", tryCatch(callback_error(), error = conditionMessage)))

# Primitive restrictions apply to direct calls, aliases, .Internal and
# local evaluation, including bytecode and a first-use lazy binding.
original <- getOption("digits")
cases <- list(
    function() options(digits = 3L),
    function() .Internal(options(list(digits = 3L))),
    function() { alias <- options; alias(digits = 3L) },
    function() eval(quote(options(digits = 3L))),
    function() do.call("options", list(digits = 3L)),
    function() setwd("/"),
    function() Sys.setenv(THREAD_TEST_VALUE = "hello"),
    function() file("unused", "r"),
    function() dyn.load("unavailable"),
    function() .External("unavailable"),
    function() .External2("unavailable"),
    function() .C("unavailable")
)
for (f in cases) for (fun in list(f, compiler::cmpfun(f))) {
    err <- tryCatch(wait(background(fun())), error = identity)
    stopifnot(inherits(err, "error"), grepl("not supported in a background interpreter",
                                           conditionMessage(err), fixed = TRUE))
}
stopifnot(identical(getOption("digits"), original),
          identical(wait(background(sum(1:50))), 1275L))
cat("Nested native scopes and worker primitive dispatch passed\n")
