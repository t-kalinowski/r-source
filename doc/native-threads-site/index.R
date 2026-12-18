# Render the recorded operations without evaluating them or loading the packages.
version <- commandArgs(trailingOnly = TRUE)
results <- read.csv("tests/native-thread/compatibility/results.csv",
                    colClasses = "character", na.strings = character())
source("tests/native-thread/compatibility/probes.R")
stopifnot(length(version) == 1L, identical(results$package, names(probes)),
          all(results$serial == "match"), all(results$postjoin == "match"))

escape <- function(x) {
    x <- gsub("&", "&amp;", x, fixed = TRUE)
    x <- gsub("<", "&lt;", x, fixed = TRUE)
    gsub('"', "&quot;", x, fixed = TRUE)
}

calls <- vapply(probes, deparse1, "", collapse = "\n", width.cutoff = 64L)
options <- with(results, sprintf(
    '<option value="%s" data-call="%s" data-active="%s" data-error="%s">%s %s</option>',
    package, escape(calls), active, escape(worker_message), package, version))
page <- readLines("doc/native-threads-site/index.html")
page <- gsub("@VERSION@", version, page, fixed = TRUE)
page[page == "@PACKAGES@"] <- paste(options[order(tolower(results$package))], collapse = "\n")
writeLines(page)
