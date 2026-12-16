options(threads = 3L, threads.direct = TRUE, warn = 2)
x <- c(a = "abc 42", b = "\u00e9X 5", c = NA_character_, d = "", e = "a,b,c")
match_text <- function(x) {
    list(grep("^[a-z]", x, value = TRUE), grepl("\\d+$", x, perl = TRUE),
         strsplit(x, c("", " ", ",")), strsplit(x, "[, ]+", perl = TRUE),
         regexec("^([a-z]+) ([0-9]+)$", x), gregexpr("[0-9]", x),
         regexpr("(?<number>[0-9]+)", x, perl = TRUE),
         gregexpr("(?<letter>[a-z])", x, perl = TRUE),
         sub("([a-z]+)", "\\1!", x), gsub("[a-z]", "#", x, perl = TRUE),
         gsub("b", "B", x, fixed = TRUE), strsplit(x, " ", fixed = TRUE),
         abbreviate(c("June", "Tuesday", "Weekend"), 2L))
}
inputs <- rep(list(x, rev(x), iconv(x, to = "latin1"), x[0]), 3L)
expected <- lapply(inputs, match_text)
for (f in list(match_text, compiler::cmpfun(match_text))) {
    invisible(gc())
    stopifnot(identical(mtlapply(inputs, f), expected))
}
bytes <- c("\xffABC", "abc")
Encoding(bytes) <- "bytes"
byte_match <- function(x) list(gsub("A", "a", x, useBytes = TRUE),
                              strsplit(x, "A", useBytes = TRUE))
stopifnot(identical(wait(background(byte_match, bytes)), byte_match(bytes)))

# Errors while compiling a pattern can occur with buffers and tables
# still live. Catch the error and reuse the same interpreter immediately.
recover <- function(i) {
    for (j in 1:15) {
        err <- tryCatch(suppressWarnings(strsplit(c("x1", "x2"), c("x", "("),
                                                perl = i %% 2L == 0L)),
                        error = identity)
        stopifnot(inherits(err, "error"))
    }
    gsub("z", "a", "zzz", perl = TRUE)
}
stopifnot(identical(mtlapply(1:6, recover), rep(list("aaa"), 6L)),
          thread_info()$snapshot_workers == 0L)

# A warning in the middle of the match leaves a live pattern. An inner
# error must keep it usable. Cancellation must release it before exit.
bad <- c("a", "\xff", "b")
Encoding(bad) <- "UTF-8"
match_bad <- function(perl, block = NULL) {
    withCallingHandlers(grepl("[ab]", bad, perl = perl), warning = function(w) {
        err <- tryCatch(suppressWarnings(grep("(", "x", perl = TRUE)), error = identity)
        stopifnot(inherits(err, "error"))
        if (!is.null(block)) wait(block)
        invokeRestart("muffleWarning")
    })
}
for (perl in c(TRUE, FALSE)) {
    stopifnot(identical(wait(background(match_bad, perl)), c(TRUE, FALSE, TRUE)))
    gate <- FALSE
    parent <- background({ while (!gate) {} ; TRUE })
    reader <- background(match_bad, perl, parent)
    while (!resolved(reader) && !thread_info(reader)[["waiting"]]) thread_poll()
    if (resolved(reader)) wait(reader)
    stopifnot(thread_info(reader)[["waiting"]] == 1)
    invisible(gc())
    stopifnot(cancel(reader), inherits(tryCatch(wait(reader), error = identity),
                                      "thread_cancelled"))
    gate <- TRUE
    stopifnot(wait(parent), identical(wait(background(match_bad, perl)), c(TRUE, FALSE, TRUE)))
}
cat("Direct fixed, TRE and PCRE matching, captures, bytes and recovery passed\n")
