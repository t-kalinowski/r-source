# Check the stock results during a running job and after cancellation.
setwd(tempdir())
source("/study/probes.R")
check_probes <- function() {
    stopifnot(identical(eval(probes$lubridate), "2024-02-29"),
              identical(Sys.getlocale(), locale),
              identical(eval(probes$renv), "ggplot2"))
}

library(lubridate)
locale <- Sys.getlocale()
job <- base::background(repeat {})
while (base::thread_status(job) == "queued") {}
stopifnot(base::thread_status(job) == "running")
library(renv)
check_probes()
stopifnot(base::thread_status(job) == "running", base::cancel(job))
stopifnot(inherits(tryCatch(base::wait(job), error = identity), "thread_cancelled"))
check_probes()
message("Both probes matched stock R during the job and after cancel() and wait().")
