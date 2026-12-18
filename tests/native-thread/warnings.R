options(threads = 2L, warn = 0L)
seen <- list()
observe <- function(expr) {
    withCallingHandlers(expr, warning = function(w) {
        seen[[length(seen) + 1L]] <<- w
        invokeRestart("muffleWarning")
    })
}

f <- background({
    warning(warningCondition("precision", index = 3L, class = "precision_warning",
                             call = quote(measure(x))))
    suppressWarnings(warning("handled in worker"))
    sqrt(-1)
})
stopifnot(is.nan(observe(wait(f))), length(seen) == 2L,
          inherits(seen[[1]], "precision_warning"), identical(seen[[1]]$index, 3L),
          identical(conditionCall(seen[[1]]), quote(measure(x))),
          identical(conditionMessage(seen[[1]]), "precision"),
          grepl("NaNs", conditionMessage(seen[[2]])))
# Repeated waits use the cached value and do not signal the warning again.
stopifnot(is.nan(wait(f)), identical(thread_status(f), "succeeded"))

f <- background({ warning("before failure"); stop("failed") })
got <- tryCatch(observe(wait(f)), error = identity)
stopifnot(length(seen) == 3L, identical(conditionMessage(seen[[3]]), "before failure"),
          inherits(got, "thread_error"), identical(conditionMessage(got), "failed"))
seen <- list()
result <- observe(mtlapply(1:6, function(i) { warning(paste0("item", i)); i }))
stopifnot(identical(result, as.list(1:6)),
          identical(sort(vapply(seen, conditionMessage, "")), paste0("item", 1:6)))
# The main interpreter's warning policy applies on delivery.
f <- background({ warning("strict"); 7L })
while (!resolved(f)) thread_poll()
options(warn = 2L)
promoted <- tryCatch(wait(f), error = identity)
stopifnot(inherits(promoted, "error"), grepl("strict", conditionMessage(promoted)),
          identical(wait(f), 7L))
cat("Warning delivery, local handlers, cached results and main warning policy passed\n")
