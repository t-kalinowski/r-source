options(threads = 3L, warn = 2)

compare <- function(a, b) list(a < b, b >= a, a == b)
x <- c("Z", "aa", "a", "z", "\u00e4", NA)
y <- c("a", "AA", "A", "\u00e5", "z", "")
check <- function(x, y) {
    jobs <- lapply(1:6, function(i) background(compare, x, y))
    results <- lapply(jobs, wait)
    expected <- compare(x, y)
    for (got in results) stopifnot(identical(got, expected))
}

# Exercise lazy initialization before the session's first comparison.
check(x, y)
if (capabilities("ICU")) {
    for (locale in c("ASCII", "en_US", "sv_SE", "ASCII")) {
        icuSetCollate(locale = locale)
        check(x, y)
        check(iconv(x, to = "latin1"), y)
    }
}

# Changing the date parser's locale does not replace the shared collator.
old_time <- Sys.getlocale("LC_TIME")
stopifnot(identical(wait(background(Sys.setlocale("LC_TIME", "C"))), "C"),
          identical(Sys.getlocale("LC_TIME"), "C"))
invisible(Sys.setlocale("LC_TIME", old_time))

# A running job can still use libc's locale or the current ICU collator.
old <- Sys.getlocale("LC_COLLATE")
job <- background(repeat {})
while (thread_status(job) == "queued") {}
blocked <- function(expr) {
    err <- tryCatch(expr, error = identity)
    stopifnot(inherits(err, "error"), grepl("locale", conditionMessage(err)))
}
blocked(Sys.setlocale("LC_COLLATE", "C"))
if (capabilities("ICU")) blocked(icuSetCollate(locale = "default"))
stopifnot(identical(Sys.getlocale("LC_COLLATE"), old), cancel(job))
invisible(tryCatch(wait(job), error = identity))
stopifnot(Sys.setlocale("LC_COLLATE", "C") == "C")
check(x, y)
invisible(Sys.setlocale("LC_COLLATE", old))
cat("Session collation and per-call string conversions passed\n")
