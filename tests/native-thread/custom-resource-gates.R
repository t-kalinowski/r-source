# The threadpolicy binary must have been built using pristine R of the same
# release. Point R_LIBS at the resulting installed-library directory.
library(threadpolicy)
options(threads = 1L)
available <- function() stopifnot(identical(wait(background(42L)), 42L))
denied <- function(pattern) {
    error <- try(background(42L), silent = TRUE)
    stopifnot(inherits(error, "try-error"),
              grepl(pattern, as.character(error), fixed = TRUE))
}

available()
before <- native_custom_stats()
x <- native_custom_vector()
stopifnot(length(x) == 4096L, identical(x[c(1L, 4096L)], c(1, 4096)),
          native_custom_stats()[["allocation_live"]] == 1L)
denied("custom-allocated R vectors")
rm(x)
invisible(gc())
invisible(gc())
stopifnot(native_custom_stats()[["allocation_live"]] == 0L,
          native_custom_stats()[["allocation_frees"]] > before[["allocation_frees"]])
available()
cat("PASS: custom vector allocator blocks submission while live, then resumes after GC\n")

for (failure in c("null", "error")) {
    before <- native_custom_stats()
    error <- try(native_custom_vector(failure = failure), silent = TRUE)
    stopifnot(inherits(error, "try-error"),
              native_custom_stats()[["allocation_live"]] == 0L,
              native_custom_stats()[["allocation_calls"]] > before[["allocation_calls"]])
    if (failure == "error")
        stopifnot(grepl("fixture allocator nonlocal failure", as.character(error), fixed = TRUE))
    available()
    cat("PASS: allocator", failure, "failure rolls back submission gate\n")
}

before <- native_custom_stats()
con <- native_custom_connection()
stopifnot(isOpen(con), length(readBin(con, "raw", n = 1L)) == 0L,
          native_custom_stats()[["connection_opens"]] == before[["connection_opens"]] + 1L)
denied("custom native connections")
close(con)
stopifnot(native_custom_stats()[["connection_closes"]] == before[["connection_closes"]] + 1L,
          native_custom_stats()[["connection_destroys"]] == before[["connection_destroys"]] + 1L)
available()
cat("PASS: custom connection blocks submission until close and callback destruction\n")
cat("All custom allocator and connection gate checks passed.\n")
