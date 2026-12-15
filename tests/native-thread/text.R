options(threads = 3L, warn = 2)
words <- c("  abc 100", NA_character_, "X 2", "letters", "123", "")
text <- function(x) {
    x <- trimws(x)
    list(grep("^[a-z]", x), grepl("[0-9]+$", x, perl = TRUE),
         sub(" ", "-", x, fixed = TRUE), gsub("[0-9]", "#", x),
         strsplit(x, " ", fixed = TRUE), regexpr("[0-9]+", x),
         gregexpr("[a-z]", x), regexec("^([a-z]+) ([0-9]+)$", x),
         tolower(x), toupper(x), chartr("ab", "xy", x))
}
stopifnot(identical(wait(background(text(words))), text(words)))
batches <- rep(list(words, rev(words), words[1L]), 7L)
stopifnot(identical(mtlapply(batches, text), lapply(batches, text)))

# Named quantiles use the base text formatting path.
x <- seq_len(100L)
stats <- function(x) list(quantile(x), format(x), formatC(x), format.info(x))
stopifnot(identical(wait(background(stats(x))), stats(x)))

# An export resolved by the main interpreter may depend on base regexps.
paths <- c("a/b.csv", "d/e.pdf", "f")
expected <- tools::file_ext(paths)
stopifnot(identical(wait(background(tools::file_ext(paths))), expected),
          identical(wait(background(dirname(paths))), dirname(paths)))
cat("Worker text matching, formatting and named quantiles passed\n")
