# Exercise both observed locale restrictions and recovery in the same process.
setwd(tempdir())
source("/study/probes.R")
check_locale_error <- function(expr) {
    e <- tryCatch(expr, error = identity)
    stopifnot(inherits(e, "error"), grepl("cannot change locale", conditionMessage(e)))
    message(conditionMessage(e))
}

library(lubridate)
job <- base::background(repeat {})
while (base::thread_status(job) == "queued") {}
stopifnot(base::thread_status(job) == "running")
check_locale_error(library(renv))
check_locale_error(eval(probes$lubridate))
stopifnot(base::thread_status(job) == "running", base::cancel(job))
stopifnot(inherits(tryCatch(base::wait(job), error = identity), "thread_cancelled"))
library(renv)
stopifnot(identical(eval(probes$lubridate), "2024-02-29"),
          identical(eval(probes$renv), "ggplot2"))
message("Both operations succeeded after cancel() and wait().")
