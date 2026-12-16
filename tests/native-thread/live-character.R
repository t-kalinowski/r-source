options(threads = 3L, threads.direct = TRUE, warn = 2)

x <- c(a = "Abcd", b = "A\u00e9B", c = "Z", d = NA_character_, e = "", f = "x.y")
recode <- function(x) {
    y <- x
    substr(y, 1:3, 2:4) <- c("XY", "z")
    list(substr(x, 1:3, 2:4), substring(x, 2L), y,
         startsWith(x, c("A", "x.")), endsWith(x, "B"),
         tolower(x), toupper(x), chartr("a-zA-Z", "A-Za-z", x),
         strrep(x, 0:2), strtrim(x, 1:3),
         strtoi(c("-2", "0x2f", "not a number", NA)))
}
inputs <- rep(list(x, rev(x), unname(x), iconv(x, to = "latin1")), 3L)
expected <- lapply(inputs, recode)
for (fun in list(recode, compiler::cmpfun(recode)))
    stopifnot(identical(mtlapply(inputs, fun), expected))
stopifnot(identical(x[[1L]], "Abcd"))
job <- background(substr("abc", 1:1000000, 2:1000001))
stopifnot(identical(wait(job), "ab"), thread_info(job)[["peak_heap_bytes"]] < 1e6)

# A caught failure must release translation tables even if the job
# keeps evaluating. A later call reuses the same worker.
repeat_bad <- function(i) {
    for (j in 1:25) {
        old <- if (i %% 2L) "ab" else "c-a"
        bad <- tryCatch(chartr(old, "x", "abc"), error = identity)
        stopifnot(inherits(bad, "simpleError"))
    }
    chartr("a-c", "1-3", "abc")
}
stopifnot(identical(mtlapply(1:9, repeat_bad), rep(list("123"), 9L)),
          thread_info()$snapshot_workers == 0L)
cat("Direct substring, replacement, case, width and translation passed\n")
