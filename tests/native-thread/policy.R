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

# An indirect call sees the same process state and the same restrictions.
cwd <- getwd()
directory <- tempdir()
cases <- list(
    function() setwd(directory),
    function() { alias <- setwd; alias(directory) },
    function() eval(quote(setwd(directory))),
    function() do.call("setwd", list(directory))
)
for (f in cases) for (fun in list(f, compiler::cmpfun(f))) {
    stopifnot(identical(wait(background(fun())), cwd),
              identical(getwd(), normalizePath(directory)))
    setwd(cwd)
}
stopifnot(wait(background(Sys.setenv(THREAD_TEST_VALUE = "hello"))),
          identical(Sys.getenv("THREAD_TEST_VALUE"), "hello"),
          wait(background(Sys.unsetenv("THREAD_TEST_VALUE"))),
          identical(Sys.getenv("THREAD_TEST_VALUE"), ""))
stopifnot(identical(wait(background(system("printf answer", intern = TRUE))), "answer"))
change <- function() {
    old <- setwd(directory)
    on.exit(setwd(old))
    stop("in temporary directory")
}
stopifnot(identical(tryCatch(wait(background(change())), error = conditionMessage),
                    "in temporary directory"), identical(getwd(), cwd))
load <- function() dyn.load("unavailable")
stopifnot(identical(tryCatch(wait(background(load())), error = conditionMessage),
                    tryCatch(load(), error = conditionMessage)))
# A native callback can initialize a second DLL and its translations
# without returning to the scheduler or replaying the callback.
stopifnot(!"nativecompat" %in% loadedNamespaces())
load <- function() native_callback(function() {
    bindtextdomain("nativecompat", directory)
    nativecompat::offset_value(10L)
})
stopifnot(identical(wait(background(load())), 21L),
          "nativecompat" %in% loadedNamespaces())
capture <- function() capture.output(cat("one\n"), print(2L))
stopifnot(identical(wait(background(capture())), capture()), sink.number() == 0L)

# A time limit set inside a callback is checked while the session is
# parked. Its on.exit cleanup must leave the next job free to run.
limited <- function() {
    on.exit(setTimeLimit())
    setTimeLimit(elapsed = 0.01, transient = TRUE)
    repeat {}
}
problem <- tryCatch(wait(background(limited())), error = identity)
stopifnot(inherits(problem, "thread_error"),
          identical(conditionMessage(problem), gettext("reached elapsed time limit")),
          identical(wait(background(setTimeLimit())), NULL))

for (f in list(function() thread_poll(), function() eval(quote(thread_poll())))) {
    err <- tryCatch(wait(background(f())), error = identity)
    stopifnot(inherits(err, "thread_error"),
              grepl("not supported in a shared-heap worker", conditionMessage(err), fixed = TRUE))
}
missing_routine <- function() .C("unavailable", PACKAGE = "threadpolicy")
err <- tryCatch(wait(background(missing_routine())), error = identity)
stopifnot(inherits(err, "thread_error"),
          identical(conditionMessage(err), tryCatch(missing_routine(), error = conditionMessage)),
          identical(getwd(), cwd), identical(wait(background(sum(1:50))), 1275L))
cat("Nested native scopes and worker primitive dispatch passed\n")
