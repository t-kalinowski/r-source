options(threads = 2L, warn = 2)
library(threadpolicy)
# Ordinary strings retain encoding, NA and empty-string identity.
utf8 <- enc2utf8("fa\u00e7ade")
latin1 <- iconv(utf8, from = "UTF-8", to = "latin1")
bytes <- rawToChar(as.raw(c(0xfe, 0xff)))
Encoding(bytes) <- "bytes"
values <- c(NA_character_, "", "NA", utf8, latin1, bytes, "same", "same")
x <- rep(values, 10000L)
original <- x
first <- background(x)
again <- background(x)
child <- then(first, function(y) { gc(); y })
a <- wait(first)
b <- wait(again)
third <- wait(child)
info <- thread_info(first)
stopifnot(info[["input_shared_bytes"]] > 0,
          info[["input_shared_bytes"]] == info[["result_shared_bytes"]],
          thread_info(again)[["input_snapshot_bytes"]] < 20000,
          thread_info(child)[["result_snapshot_bytes"]] < 20000,
          identical(a, x), identical(b, x), identical(third, x),
          identical(Encoding(a), Encoding(x)))
a[1L] <- "local"
x[2L] <- "main"
stopifnot(identical(wait(first), original), identical(b, original),
          is.na(x[1L]), identical(a[2L], ""))

# The first genuine native mutation drops the source vector's references
# to the original strings. Queued work and retained results keep their data.
options(threads = 1L)
# Reading a few strings must not allocate a pointer per distinct string
# on either heap. Use one worker to compare its live vector cells.
n <- 262147L
keys <- sprintf("key-%06d", seq_len(n))
used <- function() gc()[2L, "used"]
before <- wait(background(used()))
probe <- background({
    first <- keys[[1L]]
    last <- keys[[n]]
    gc()
    list(first, last, used() - before, keys)
})
stopifnot(wait_any(list(probe)) == 1L)
before <- used()
answer <- wait(probe)
stopifnot(identical(answer[1:2], list("key-000001", "key-262147")),
          answer[[3L]] < n / 8,
          identical(answer[[4L]][[257L]], "key-000257"),
          identical(answer[[4L]][[n]], answer[[2L]]),
          used() - before < n / 8)
rm(probe, answer, keys)
invisible(gc())
thread_poll()

unique_text <- sprintf("entry-%05d", 1:50000)
hold <- background(repeat {})
while (thread_status(hold) == "queued") {}
queued <- background(unique_text)
detached <- background(unique_text, shared = FALSE)
stopifnot(thread_info(queued)[["input_shared_bytes"]] >= 11 * length(unique_text),
          thread_info(detached)[["input_shared_bytes"]] == 0)
native_replace_strings(unique_text)
gc()
stopifnot(all(unique_text == "replacement"), cancel(hold))
expected <- sprintf("entry-%05d", 1:50000)
stopifnot(identical(wait(queued), expected), identical(wait(detached), expected))

# An imported string table stays live without any future handle. Reading
# one element and writing a copy must not change its siblings.
returned <- wait(background(sprintf("row-%05d", 1:20000)))
gc()
thread_poll()
stopifnot(identical(returned[20000L], "row-20000"))
changed <- background({
    original_row <- returned[1L]
    y <- returned
    y[2L] <- "changed"
    gc()
    list(original_row, y[2L], returned[2L])
})
stopifnot(identical(wait(changed), list("row-00001", "changed", "row-00002")))
passed <- background(returned)
stopifnot(identical(wait(passed), returned), thread_info(passed)[["input_snapshot_bytes"]] < 20000)
native_replace_strings(returned)
stopifnot(all(returned == "replacement"), identical(wait(passed)[1L], "row-00001"))

v <- rep(c("one", NA, "two"), 5000L)
summary_text <- function(z) {
    list(paste(z, z), tapply(seq_along(z), z, sum), sort(z), unique(z),
         grepl("tw", z), nchar(z), rle(z)$values)
}
stopifnot(identical(wait(background(summary_text(v))), summary_text(v)))
missing_text <- rep(NA_character_, 100L)
stopifnot(identical(wait(background(missing_text)), missing_text))
cat("Shared character storage, encoding and detachment passed\n")
