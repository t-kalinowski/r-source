options(threads = 2L, warn = 2)
# Preserve instants on both sides of a daylight-saving transition. Time
# zone parsing/formatting happens on the caller. Subsetting and arithmetic
# only need epoch seconds and the original time-zone attribute.
start <- as.POSIXct("2026-11-01 00:45:00", tz = "America/New_York")
stamps <- start + seq(0, by = 900, length.out = 128L)
gaps <- as.difftime(seq_len(128L), units = "mins")
observations <- data.frame(when = stamps, elapsed = gaps, value = 1:128)
job <- background(observations)
stopifnot(identical(wait(job), observations),
          identical(wait(background(stamps[20:2])), stamps[20:2]),
          identical(wait(background(stamps + gaps)), stamps + gaps),
          identical(wait(background(stamps - start)), stamps - start),
          identical(wait(background(mean(gaps))), mean(gaps)))
part <- function(i) observations[observations$when >= stamps[i], ]
stopifnot(identical(mtlapply(1:8, part), lapply(1:8, part)))
stamp <- wait(background(Sys.time()))
stopifnot(identical(class(stamp), c("POSIXct", "POSIXt")),
          is.finite(as.numeric(stamp)))
# Calendar conversions can temporarily modify the process time zone.
zone <- Sys.getenv("TZ", unset = NA_character_)
job <- background(as.POSIXlt(stamps, tz = "UTC"))
stopifnot(identical(wait(job), as.POSIXlt(stamps, tz = "UTC")),
          thread_info(job)[["exclusive"]] == 1,
          identical(Sys.getenv("TZ", unset = NA_character_), zone))
cat("Worker clocks and time-valued columns preserve zones and units\n")
