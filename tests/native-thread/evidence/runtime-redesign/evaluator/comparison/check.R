source("common.R")
results <- readRDS(path)
stopifnot(length(results) == 240L)

for (mode in c("eval", "compiled")) {
    for (fn in c("straight", "dots", "many", "context")) {
        for (i in as.character(1:10)) {
            key <- paste(mode, fn, i)
            ref <- results[[paste(key, 0L)]]
            if (!identical(results[[paste(key, 1L)]], ref))
                stop("width one differs from lapply() for ", key)
            if (fn == "straight" && i %in% names(unused)) {
                error <- list(c("simpleError", "error", "condition"),
                              unused[[i]], quote(FUN(X[[i]], ...)))
                stopifnot(identical(ref, list(error, list())))
                ref[[1L]][[1L]] <- c("thread_error", error[[1L]])
            } else {
                stopifnot(length(ref[[1L]]) == 4L, identical(ref[[2L]], list()))
            }
            if (!identical(results[[paste(key, 3L)]], ref))
                stop("unexpected result at width three for ", key)
        }
    }
}
cat("80 maps matched at width one. Four errors gained thread_error at width three.\n")
