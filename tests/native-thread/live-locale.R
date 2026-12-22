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

# Change the collation while the same job is comparing strings. Each
# round must use the current settings, including after ICU is reset.
old <- Sys.getlocale("LC_COLLATE")
gate <- new.env()
gate$round <- 0L
gate$seen <- 0L
job <- background({
    for (i in 1:12) {
        while (gate$round != i) compare(x, y)
        gate$answer <- compare(x, y)
        gate$seen <- i
    }
    TRUE
})
for (i in 1:12) {
    stopifnot(Sys.setlocale("LC_TIME", old_time) == old_time)
    if (i %% 2L) {
        stopifnot(Sys.setlocale("LC_COLLATE", "C") == "C")
    } else {
        stopifnot(Sys.setlocale("LC_COLLATE", old) == old)
        if (capabilities("ICU")) icuSetCollate(locale = "en_US")
    }
    expected <- compare(x, y)
    gate$round <- i
    while (gate$seen != i && !resolved(job)) thread_poll()
    stopifnot(identical(gate$answer, expected))
}
stopifnot(isTRUE(wait(job)), thread_info(job)[["exclusive"]] == 0)

# Reapplying the current character locale is safe. Changing it could
# invalidate a converter that a parked interpreter will resume using.
ctype <- Sys.getlocale("LC_CTYPE")
job <- background(repeat {})
while (thread_status(job) == "queued") {}
blocked <- function(expr) {
    err <- tryCatch(expr, error = identity)
    stopifnot(inherits(err, "error"), grepl("locale", conditionMessage(err)))
}
stopifnot(Sys.setlocale("LC_CTYPE", ctype) == ctype)
other <- if (ctype == "C") "C.UTF-8" else "C"
blocked(Sys.setlocale("LC_CTYPE", other))
blocked(Sys.setlocale("LC_ALL", other))
stopifnot(identical(Sys.getlocale("LC_CTYPE"), ctype), cancel(job))
invisible(tryCatch(wait(job), error = identity))
stopifnot(Sys.setlocale("LC_COLLATE", "C") == "C")
check(x, y)
invisible(Sys.setlocale("LC_COLLATE", old))
cat("Session collation and per-call string conversions passed\n")
