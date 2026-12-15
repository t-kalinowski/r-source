options(threads = 1L, warn = 2)
# Load and resolve on the submitting thread, including a non-exported
# dependency. The package contains both ordinary R and native routines.
stopifnot(identical(nativecompat::offset_value(10L), 21L))
f <- background(nativecompat::offset_value(1:10))
stopifnot(identical(wait(f), nativecompat::offset_value(1:10)))
use <- compiler::cmpfun(function(x) nativecompat::offset_value(x))
stopifnot(identical(wait(background(use(1:5))), use(1:5)))
get_value <- `::`
stopifnot(identical(wait(background(get_value(nativecompat, offset_value)(1L))), 3L))
g <- background(function(x) nativecompat::offset_value(x))
h <- then(g, function(fun) fun(6L))
stopifnot(identical(wait(h), 13L), identical(wait(g)(6L), 13L))

# An export belongs to the current task. A dynamic call on the same worker
# cannot inherit a previous job's imports. Avoid running a loader at capture.
expect_error <- function(expr, text) {
    err <- tryCatch(expr, error = identity)
    stopifnot(inherits(err, "error"), grepl(text, conditionMessage(err), fixed = TRUE))
}
expect_error(wait(background(eval(quote(nativecompat::offset_value(1L))))), "not captured")
expect_error(wait(background(nativecompat:::double_value(2L))), "not captured")
expect_error(wait(background(nativecompat::double_value(2L))), "not exported")
expect_error(wait(background(nativecompat::cold_export(2L))), "resolve")
stopifnot(identical(nativecompat::cold_export(2L), 1L),
          identical(wait(background(nativecompat::cold_export(2L))), 1L))
expect_error(wait(background(no_such_thread_package::foo())), "not captured")
invisible(nativecompat::native_make)
expect_error(wait(background(nativecompat::native_make(1L))), "external pointer")
stopifnot(identical(wait(background(20L + 22L)), 42L))
cat("Resolved namespace exports and per-job import isolation passed\n")
