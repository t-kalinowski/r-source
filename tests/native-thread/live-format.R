options(threads = 3L, threads.direct = TRUE, warn = 2)

# Even a comparison can enter the deparser. Make the first comparison
# on workers while the session is using the same formatting routines.
language <- function(expr) {
    for (i in 1:20) {
        if (!(expr == "a + b")) stop("changed rendering")
        if (quote(a) == quote(b)) stop("changed symbol")
    }
    TRUE
}
jobs <- lapply(1:3, function(i) background(language, quote(a + b)))
stopifnot(language(quote(a + b)))
invisible(gc())
for (job in jobs) stopifnot(isTRUE(wait(job)))

render <- function(x, z) {
    list(as.character(x), paste0("z=", z), as.character(z),
         deparse(quote(a + b * f(2L, "abc", x = x[[3L]]))),
         deparse(quote(pkg::foo(x + 2, a %op% b))), deparse(x),
         deparse(list(x, z, "plain", "quote \" and \\", NA_character_, TRUE)),
         deparse(function(x, y = 1) x^(y + 2)), deparse(1:5))
}
x <- c(-1.25, NA, 0, 1.2e30, NaN, Inf, -Inf, pi)
z <- c(0i, 1 - 1.5i, NA_complex_, 1e-9 + 3.45i)
for (decimal in c(".", ",")) {
    options(OutDec = decimal, scipen = if (decimal == ".") 0 else 9)
    jobs <- lapply(1:6, function(i) background(render, x, z))
    expected <- render(x, z)
    invisible(gc())
    for (job in jobs) stopifnot(identical(wait(job), expected))
}
stopifnot(thread_info()$snapshot_workers == 0L)
cat("Worker numeric formatting, deparsing and language comparisons passed\n")
