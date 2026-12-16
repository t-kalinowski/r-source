options(threads = 4L, threads.direct = TRUE, warn = 2)

clocks <- function() list(now = Sys.time(), cpu = proc.time())
jobs <- lapply(1:8, function(i) background(clocks))
reference <- clocks()
for (job in jobs) {
    value <- wait(job)
    stopifnot(thread_info(job)[["direct"]] == 1,
              identical(attributes(value$now), attributes(reference$now)),
              is.finite(as.numeric(value$now)),
              identical(attributes(value$cpu), attributes(reference$cpu)),
              all(is.finite(value$cpu)), all(value$cpu >= 0))
}

# Only the session does calendar conversion. Epoch arithmetic and
# selection must preserve the attributes across a DST transition.
start <- as.POSIXct("2026-11-01 00:45:00", tz = "America/New_York")
when <- start + 900 * (0:127)
gaps <- as.difftime(seq_along(when), units = "mins")
dat <- data.frame(when, gaps, index = seq_along(when))
report <- function(i) list(when[i:1], when + gaps, when - start, mean(gaps),
                           dat[dat$when >= when[i], ])
stopifnot(identical(mtlapply(1:6, report), lapply(1:6, report)),
          inherits(tryCatch(wait(background(as.POSIXlt(when, tz = "UTC"))),
                            error = identity), "thread_error"))
