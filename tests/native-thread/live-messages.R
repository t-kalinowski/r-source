options(threads = 2L, warn = 2)

fail <- function(...) stop(...)
jobs <- list(background(fail, "upstream failure"),
             background(fail, "item ", 3L, " failed"))
expected <- c("upstream failure", "item 3 failed")
for (i in seq_along(jobs)) {
    problem <- tryCatch(wait(jobs[[i]]), thread_error = identity)
    stopifnot(inherits(problem, "thread_error"),
              identical(conditionMessage(problem),
                        paste0("background evaluation failed: ", expected[i])))
}

describe <- function(...) list(...length(), ...names(), ...elt(2L),
                               paste0("item ", ...elt(2L)),
                               lapply(list(...), as.character),
                               lapply(list(...), typeof))
jobs <- list(background(describe, "item", id = 3L),
             background(describe, "item", id = 4L))
for (i in seq_along(jobs))
    stopifnot(identical(wait(jobs[[i]]), describe("item", id = i + 2L)))
cat("Direct message construction, dots and local lapply passed\n")
