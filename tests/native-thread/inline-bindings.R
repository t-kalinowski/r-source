# Bytecode can hold scalars directly in an environment binding. Locking
# such a binding must preserve its value and reject later assignment.
locked <- compiler::cmpfun(function(all) {
    n <- 0L
    for (i in 1:10) n <- n + i
    x <- n / 2
    flag <- n > 1L
    if (all) lockEnvironment(environment(), bindings = TRUE)
    else {
        lockBinding("n", environment())
        lockBinding("x", environment())
        lockBinding("flag", environment())
    }
    list(n, x, flag,
         tryCatch({ n <- 99L; FALSE }, error = function(e) TRUE),
         tryCatch({ x <- 5; FALSE }, error = function(e) TRUE),
         tryCatch({ flag <- FALSE; FALSE }, error = function(e) TRUE),
         n, x, flag)
})
expected <- list(55L, 27.5, TRUE, TRUE, TRUE, TRUE, 55L, 27.5, TRUE)
for (all in c(TRUE, FALSE)) stopifnot(identical(locked(all), expected))
for (all in c(TRUE, FALSE))
    stopifnot(identical(wait(background(locked(all))), expected))
cat("Locking bytecode scalar bindings passed\n")
