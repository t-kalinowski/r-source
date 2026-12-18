options(warn = 2, threads = 2L)

# A result has the same visibility on first and cached waits, in the
# caller, a dependent job and compiled code.
fetch <- compiler::cmpfun(function(f) withVisible(wait(f)))
f <- background(invisible(42L))
g <- background(wait(f))
h <- background(withVisible(wait(f)))
expected <- withVisible(invisible(42L))
stopifnot(identical(withVisible(wait(f)), expected),
          identical(fetch(f), expected), identical(fetch(g), expected),
          identical(wait(h), expected),
          identical(fetch(background(42L)), withVisible(42L)),
          identical(fetch(background(x <- 5L)), withVisible(x <- 5L)),
          identical(fetch(then(f, function(x) invisible(x + 1L))),
                    withVisible(invisible(43L))))

# A warning handler may perform another wait and change visibility.
options(warn = 0L)
w <- background({ warning("hidden"); invisible(NULL) })
value <- withCallingHandlers(withVisible(wait(w)), warning = function(e) {
    stopifnot(identical(conditionMessage(e), "hidden"),
              identical(fetch(w), withVisible(invisible(NULL))))
    invokeRestart("muffleWarning")
})
stopifnot(identical(value, withVisible(invisible(NULL))))
cat("Worker visibility survives repeated waits, dependencies and warning handlers\n")
