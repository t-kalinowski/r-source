options(threads = 3L, warn = 2)
library(threadpolicy)

strings <- function(x) {
    y <- x
    Encoding(y) <- "bytes"
    list(Encoding(y), Encoding(x), encodeString(x, quote = '"', width = 8L),
         enc2native(x), enc2utf8(x))
}
chars <- c("na\u00efve", NA_character_, "\n", "hi", "")
text <- rep(list(chars, iconv(chars, to = "latin1")), 4L)
stopifnot(identical(mtlapply(text, strings), lapply(text, strings)))
fmt <- function(x) list(formatC(x), formatC(x, format = "fg", digits = 3),
                        formatC(x, width = 8, format = "f", flag = "+"))
inputs <- list(1:12, as.double(2:8), c(NA_real_, pi, Inf, -Inf, 0, 1e-15))
stopifnot(identical(mtlapply(inputs, fmt), lapply(inputs, fmt)))
paths <- c("file", "x/y.txt", "~", "~/", "~////docs/", "/a/b", "/", "", NA)
parts <- function(x) list(dirname(x), basename(x), path.expand(x))
jobs <- lapply(1:6, function(i) background(parts, paths))
invisible(gc())
for (job in jobs) stopifnot(identical(wait(job), parts(paths)))

# Expand in worker-owned storage, including account names. A change
# to HOME in the caller must be visible on the next call.
expand <- function() {
    old <- Sys.getenv("HOME", unset = NA_character_)
    on.exit(if (is.na(old)) Sys.unsetenv("HOME") else Sys.setenv(HOME = old))
    inputs <- rep(list(c(paths, "~root", "~root/name", "~no-such-r-user/path")), 12L)
    for (home in c("/tmp/first home", "/tmp/second")) {
        Sys.setenv(HOME = home)
        expected <- lapply(inputs, path.expand)
        stopifnot(identical(mtlapply(inputs, path.expand), expected))
        before <- thread_info()$session_requests
        stopifnot(identical(mtlapply(inputs, path.expand), expected),
                  thread_info()$session_requests == before)
    }
    Sys.unsetenv("HOME")
    stopifnot(identical(mtlapply(inputs, path.expand), lapply(inputs, path.expand)))
}
expand()

widths <- function(x) {
    list(nchar(x, "width"), nchar(x), nchar(x, "bytes"), format.info(x),
         format(x, width = 8L, justify = "centre"))
}
labels <- c("\u754c", "caf\u00e9", "", NA, "e\u0301")
jobs <- lapply(1:6, function(i) background(widths, labels))
for (job in jobs) stopifnot(identical(wait(job), widths(labels)))

numbers <- function(x, mark)
    list(format.info(x), format(x, decimal.mark = mark, scientific = FALSE),
         format(x, scientific = TRUE, digits = 5L, decimal.mark = mark))
compact <- as.double(1:20)
marks <- rep(c(".", ","), 3)
jobs <- lapply(marks, function(mark) background(numbers, compact, mark))
values <- lapply(jobs, wait)
stopifnot(!native_materialized(compact),
          identical(values, lapply(marks, function(mark) numbers(compact, mark))))
inputs <- list(c(TRUE, FALSE, NA), c(1e5 + 2i, -1.2i), c(1.12, NA, NaN, Inf),
               matrix(1:4, 2L), setNames(1:4, letters[1:4]))
stopifnot(identical(mtlapply(inputs, numbers, mark = ","),
                    lapply(inputs, numbers, mark = ",")))
for (env in list(globalenv(), asNamespace("stats"), new.env()))
    stopifnot(identical(wait(background(format, env)), format(env)))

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
cat("Worker numeric formatting, deparsing and language comparisons passed\n")
