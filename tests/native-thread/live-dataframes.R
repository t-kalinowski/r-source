options(threads = 3L, threads.direct = TRUE, warn = 2)

rows <- function(x) {
    selected <- x[c(3L, 1L, 1L), c("g", "id", "id")]
    selected[[2L]][[1L]] <- 99L
    list(dim(x), row.names(x), selected, head(x, 2L), utils::tail(x, 2L),
         x[FALSE, ], subset(x, id > 1L), lengths(x), sapply(x, length))
}
x <- data.frame(id = 1:4, g = factor(c("a", "b", NA, "a")),
                value = c("cat", "", "cat", "dog"))
y <- x
row.names(y) <- paste0("row", 1:4)
jobs <- list(background(rows, x), background(compiler::cmpfun(rows), y),
             background(rows, x))
invisible(gc())
stopifnot(identical(wait(jobs[[1]]), rows(x)), identical(wait(jobs[[2]]), rows(y)),
          identical(wait(jobs[[3]]), rows(x)), identical(x$id, 1:4),
          identical(y$id, 1:4), identical(names(x), c("id", "g", "value")))

build <- function(x) {
    labels <- x$value
    out <- data.frame("row id" = x$id, value = labels, value = factor(labels))
    list(out, transform(out, twice = row.id * 2L), unique(labels),
         duplicated(labels, fromLast = TRUE), anyDuplicated(labels),
         which(nzchar(labels)), make.names(c("a b", "a b", "if"), unique = TRUE))
}
stopifnot(identical(mtlapply(list(x, y), build), lapply(list(x, y), build)),
          thread_info()$snapshot_workers == 0L)
cat("Data frame construction, row metadata, selection and replacement passed\n")
