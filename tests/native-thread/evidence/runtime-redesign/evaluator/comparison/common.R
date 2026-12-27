invisible(compiler::enableJIT(0L))
options(warn = 2L, warnPartialMatchArgs = TRUE, width = 100L)
path <- commandArgs(TRUE)
stopifnot(length(path) == 1L)

# Only deliberate argument errors belong in the comparison.
conflicts <- sprintf('formal argument "%s" matched by multiple actual arguments',
                     c("alpha", "beta", "gamma"))
missingArg <- "argument is missing, with no default"
unused <- c("5" = "unused arguments (alist(, 4))",
            "10" = "unused argument (more = 12)")

capture <- function(expr, errors = character()) {
    warnings <- list()
    details <- function(e) list(class(e), conditionMessage(e), conditionCall(e))
    value <- tryCatch(withCallingHandlers(expr, warning = function(e) {
        stopifnot(inherits(e, "partialMatchWarning"),
                  conditionMessage(e) == "partial argument match of 'be' to 'beta'")
        warnings[[length(warnings) + 1L]] <<- details(e)
        invokeRestart("muffleWarning")
    }), error = function(e) {
        if (!conditionMessage(e) %in% errors) stop(e)
        details(e)
    })
    list(value, warnings)
}
matching <- function(expr) capture(expr, conflicts)
