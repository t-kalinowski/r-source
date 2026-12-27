# Compare with the original interpreted [[ path, using the existing
# fixture's ALTREP class that executes R during its Length method.
invisible(compiler::enableJIT(0L))
library(threadpolicy)
observed <- function() {
    visits <- 0L
    view <- native_integer_view(c(1L, 2L), function() {
        visits <<- visits + 1L
        if (visits == 2L) stop("second length callback")
    })
    visits <- 0L
    problem <- tryCatch(view[[3L]], error = identity)
    list(visits = visits, class = class(problem), message = conditionMessage(problem))
}
print(observed())
