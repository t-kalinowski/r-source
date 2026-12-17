library(rlang)
library(matrixStats)
args <- commandArgs(TRUE)
stopifnot(length(args) == 2L, args[1] %in% c("stock", "worker"),
          dirname(find.package("rlang")) == Sys.getenv("R_LIBS"),
          dirname(find.package("matrixStats")) == Sys.getenv("R_LIBS"),
          packageVersion("rlang") == "1.3.0", packageVersion("matrixStats") == "1.6.0")

classify <- function(x) {
    c(is_function(x), is_closure(x), is_primitive(x),
      is_primitive_lazy(x), is_primitive_eager(x),
      is_reference(x, x), is_reference(x, NULL))
}
inputs <- list(mean, sum, quote, 1:10, NULL)

medians <- function(x) {
    list(rowMedians(x), colMedians(x, na.rm = TRUE),
         rowMedians(x, rows = c(3L, 1L), cols = c(TRUE, FALSE), useNames = FALSE),
         colMedians(x, rows = -1L, cols = c(4, 2, 3), na.rm = TRUE))
}
a <- matrix(1:12, 3L)
b <- matrix(c(NA_real_, 4, NaN, 9.5, 2, Inf, 0, 1, -1, 5, 3, 7),
            3L, dimnames = list(letters[1:3], LETTERS[1:4]))
mats <- list(a, b)
original <- serialize(mats, NULL)
bad_row <- function() tryCatch(rowMedians(a, rows = 99L), error = conditionMessage)

reference <- list(types = lapply(inputs, classify), medians = lapply(mats, medians),
                  error = bad_row())
stopifnot(identical(reference$medians[[1L]][[1L]], c(5.5, 6.5, 7.5)),
          is.character(reference$error), is_integer(1L))
if (args[1] == "stock") {
    saveRDS(reference, args[2])
    quit()
}
stopifnot(identical(reference, readRDS(args[2])))

options(threads = 4L, threads.direct = TRUE)
batches <- rep(inputs, 50L)
jobs <- lapply(1:4, function(i) background(lapply, batches, classify))
invisible(gc())
for (job in jobs) {
    stopifnot(identical(wait(job), rep(reference$types, 50L)),
              thread_info(job)[["direct"]] == 1,
              thread_info(job)[["native_calls"]] == 7 * length(batches))
}
stopifnot(identical(mtlapply(inputs, classify), reference$types))
blocked <- tryCatch(wait(background(is_integer, 1L)), error = identity)
stopifnot(inherits(blocked, "thread_error"),
          grepl("requires a registered shared routine", conditionMessage(blocked),
                fixed = TRUE), is_integer(1L))
cat("rlang passed 7,000 direct calls and mtlapply. An unlisted routine was refused.\n")

jobs <- lapply(1:4, function(i) background(lapply, mats, medians))
invisible(gc())
for (job in jobs) {
    stopifnot(identical(wait(job), reference$medians),
              thread_info(job)[["direct"]] == 1,
              thread_info(job)[["native_calls"]] == 8)
}
stopifnot(identical(mtlapply(rep(mats, 32L), medians), rep(reference$medians, 32L)),
          identical(serialize(mats, NULL), original),
          identical(wait(background(bad_row)), reference$error),
          identical(wait(background(rowMedians, a)), reference$medians[[1L]][[1L]]))
cat("matrixStats passed four direct jobs, 64 map tasks and error recovery.\n")
