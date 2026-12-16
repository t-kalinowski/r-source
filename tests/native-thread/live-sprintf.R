options(threads = 4L, threads.direct = TRUE, warn = 2)
library(threadpolicy)

# Either coercion can recursively enter the formatter in the same thread.
as.double.measured <- function(x, ...) {
    sprintf("inner %s", "string")
    33.25
}
as.character.measured <- function(x, ...) sprintf("inner %s", "string")
x <- structure(1L, class = "measured")
render <- function(x) sprintf("outer %.2f %s", x, x)
stopifnot(identical(render(x), "outer 33.25 inner string"))
stopifnot(identical(wait(background(render, x)), render(x)))

compose <- function(x, widths, label) {
    list(sprintf("%03d %g %%", x, x), sprintf("%*s", widths, label),
         sprintf("%2$s:%1$g", x, label), sprintf("%04d", x > 3),
         sprintf("x=%s/%s", label, label))
}
values <- as.double(1:8)
widths <- 2:9
labels <- c("a", "\u00e9", NA_character_, "ok")
jobs <- lapply(1:8, function(i) background(compose, values, widths, labels))
results <- lapply(jobs, wait)
stopifnot(!native_materialized(values), !native_materialized(widths),
          identical(results, rep(list(compose(values, widths, labels)), 8L)))
long <- strrep("a", 20000L)
grow <- function(x) {
    gctorture(TRUE)
    sprintf("[%s]%s%%", x, x)
}
stopifnot(identical(wait(background(grow, long)), paste0("[", long, "]", long, "%")),
          thread_info()$snapshot_workers == 0L)
cat("Recursive and concurrent formatting with compact and long inputs passed\n")
