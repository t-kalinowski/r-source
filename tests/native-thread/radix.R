options(threads = 3L, warn = 2)
# Exercise the first key and the small and large tie groups in later keys.
ints <- rep(c(2L, 1L, 2L, NA_integer_, 1L, 3L), 200L)
nums <- rep(c(2.5, 1.25, 3, NA_real_, Inf, -Inf, NaN, -0), 150L)
bool <- rep(c(TRUE, NA, FALSE, FALSE, TRUE), 240L)
small <- seq_along(nums) %/% 15L
words <- rep(c("c", "aa", NA, "ab", "a"), 240L)
sort_keys <- function(i) {
    last <- c(TRUE, FALSE, NA)[i]
    list(order(nums, ints, bool, method = "radix", na.last = last),
         order(ints, nums, method = "radix", na.last = last),
         order(bool, ints, method = "radix", na.last = last),
         order(small, nums, ints, method = "radix", na.last = last),
         order(small, ints, nums, method = "radix", na.last = last),
         sort(nums, decreasing = TRUE, na.last = last),
         sort(ints, na.last = last))
}
expected <- lapply(1:3, sort_keys)
jobs <- lapply(1:3, function(i) background(sort_keys(i)))
stopifnot(identical(lapply(jobs, wait), expected),
          identical(lapply(1:3, sort_keys), expected),
          all(vapply(jobs, function(j) thread_info(j)[["worker_copy_bytes"]], 0) == 0))

# A character key needs a table of pointers to worker-local strings.
# No other key should materialize while ordering by the pair.
job <- background(order(words, bool, method = "radix", na.last = NA))
stopifnot(identical(wait(job), order(words, bool, method = "radix", na.last = NA)),
          thread_info(job)[["worker_copy_bytes"]] == length(words) * .Machine$sizeof.pointer)
cat("Radix ordering preserves borrowed keys and sorts private groups\n")
