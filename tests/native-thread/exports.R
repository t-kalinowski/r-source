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

# Dynamic and qualified lookups see the loaded namespace, including
# a lazy export which has not yet been called in the session.
stopifnot(identical(wait(background(eval(quote(nativecompat::offset_value(1L))))), 3L),
          identical(wait(background(nativecompat:::double_value(2L))), 4L),
          identical(wait(background(nativecompat::cold_export(2L))), 1L),
          identical(wait(background(nativecompat::native_make(1L))),
                    nativecompat::native_make(1L)))
hidden <- tryCatch(wait(background(nativecompat::double_value(2L))), error = identity)
absent <- tryCatch(wait(background(no_such_thread_package::foo())), error = identity)
stopifnot(inherits(hidden, "thread_error"),
          grepl("not an exported object", conditionMessage(hidden), fixed = TRUE),
          inherits(absent, "thread_error"),
          grepl("cannot load namespace", conditionMessage(absent), fixed = TRUE),
          identical(wait(background(20L + 22L)), 42L))
cat("Dynamic and lazy exports from loaded namespaces passed\n")
