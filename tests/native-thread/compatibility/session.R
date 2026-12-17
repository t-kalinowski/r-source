# A new Rscript process handles every package and scenario.
args <- commandArgs(TRUE)
package <- args[[1L]]
scenario <- args[[2L]]
output <- args[[3L]]
source("/study/probes.R")
stopifnot(package %in% names(probes), getRversion() == "4.6.2",
          exists("background", baseenv(), inherits = FALSE) == (scenario != "stock"))
setwd(tempdir())
Sys.setenv(HOME = getwd())
set.seed(42)
options(threads = 2L, threads.direct = TRUE)
probe <- as.function(list(probes[[package]]), envir = .GlobalEnv)

start_job <- function() {
    job <- base::background(repeat {})
    while (base::thread_status(job) == "queued") {}
    stopifnot(base::thread_status(job) == "running")
    job
}
finish_job <- function(job) {
    stopifnot(base::thread_status(job) == "running", base::cancel(job))
    status <- tryCatch(base::wait(job), error = identity)
    stopifnot(inherits(status, "thread_cancelled"))
}

if (package == "BiocManager")
    Sys.setenv(BIOCONDUCTOR_ONLINE_VERSION_DIAGNOSIS = "FALSE", R_BIOC_VERSION = "3.24")

if (scenario == "active")
    job <- start_job()
if (scenario == "postjoin")
    stopifnot(base::wait(base::background(6 * 7)) == 42)

library(package, character.only = TRUE)
path <- file.path("/work/library", package)
stopifnot(identical(find.package(package), path))
if (package %in% c("BH", "StanHeaders", "cpp11"))
    dyn.load("/work/headers.so")
if (package == "Rcpp")
    dyn.load("/work/rcpp.so")
# The dialog and child-process libraries are normally dormant on attachment.
if (package == "askpass")
    library.dynam("askpass", "askpass", "/work/library")
if (package == "processx")
    library.dynam("client", "processx", "/work/library")

dlls <- vapply(getLoadedDLLs(), function(x) x[["path"]], "")
own <- basename(dlls[startsWith(dlls, paste0(path, "/libs/"))])
stopifnot(setequal(own, list.files(file.path(path, "libs"), pattern = "[.]so$")))
writeLines(paste(sort(own), collapse = " "), paste0(output, ".dll"))

if (scenario == "preload")
    job <- start_job()
value <- if (scenario == "worker") {
    tryCatch(base::wait(base::background(probe)), thread_error = function(e) {
        writeLines(conditionMessage(e), paste0(output, ".thread-error"))
        stop(e)
    })
} else {
    probe()
}
if (scenario %in% c("active", "preload"))
    finish_job(job)

stopifnot(length(value) > 0L)
saveRDS(value, paste0(output, ".rds"), compress = FALSE)
