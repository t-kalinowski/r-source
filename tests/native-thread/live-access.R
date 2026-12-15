options(threads = 2L, warn = 2)

# A non-local replacement must fail before the evaluator takes a writable
# binding cell, even if evaluation of the index would itself have failed.
shared <- list(17L)
replace <- function() shared[[absent]] <<- 42L
message <- tryCatch(wait(background(replace)), thread_error = conditionMessage)
stopifnot(grepl("shared environment", message, fixed = TRUE),
          identical(shared, list(17L)))

# A privately owned binding can refer to a shared list. Only the modified
# path needs copying. Reading and updating its nested fields are ordinary R.
edit <- function(x) {
    change <- function() x[[1L]][[1L]] <<- 42L
    change()
    x
}
value <- list(shared, shared)
jobs <- list(background(edit, value), background(edit, value))
for (f in jobs)
    stopifnot(identical(wait(f), list(list(42L), shared)))
stopifnot(identical(value, list(list(17L), list(17L))))
cat("Non-local replacement checks binding ownership before assignment passed\n")
