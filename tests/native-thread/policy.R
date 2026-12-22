options(threads = 1L, warn = 2)
library(threadpolicy)

# A jump caught within a native callback leaves the outer scope active.
# A jump past it restores the ordinary caller, including on.exit handlers.
nested <- function() {
    tryCatch(native_callback(function() stop("inner callback")), error = identity)
    job <- background(1L)
    stopifnot(thread_status(job) == "queued")
    job
}
for (f in list(nested, compiler::cmpfun(nested))) {
    job <- native_callback(f)
    stopifnot(identical(wait(job), 1L))
    stopifnot(identical(wait(background(1L)), 1L))
}
callback_error <- function() {
    on.exit(stopifnot(identical(wait(background(6L)), 6L)))
    native_callback(function() stop("outer callback"))
}
stopifnot(grepl("outer callback", tryCatch(callback_error(), error = conditionMessage)))

# Calling through an alias or eval() follows the same primitive policy.
cwd <- getwd()
cases <- list(
    function() setwd("/"),
    function() { alias <- setwd; alias("/") },
    function() eval(quote(setwd("/"))),
    function() do.call("setwd", list("/")),
    function() Sys.setenv(THREAD_TEST_VALUE = "hello"),
    function() file("unused", "r"),
    function() dyn.load("unavailable")
)
for (f in cases) for (fun in list(f, compiler::cmpfun(f))) {
    err <- tryCatch(wait(background(fun())), error = identity)
    stopifnot(inherits(err, "thread_error"),
              grepl("not supported in a shared-heap worker", conditionMessage(err), fixed = TRUE))
}
missing_routine <- function() .C("unavailable", PACKAGE = "threadpolicy")
err <- tryCatch(wait(background(missing_routine())), error = identity)
stopifnot(inherits(err, "thread_error"),
          identical(conditionMessage(err), tryCatch(missing_routine(), error = conditionMessage)),
          identical(getwd(), cwd), identical(wait(background(sum(1:50))), 1275L))
cat("Nested native scopes and worker primitive dispatch passed\n")
