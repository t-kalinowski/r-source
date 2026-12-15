options(threads = 2L, warn = 2)
# Reusing a local name must not capture an unrelated future or active binding.
first <- background(1L)
stopifnot(identical(wait(background({
    first <- 41L
    first + 1L
})), 42L))
called <- FALSE
makeActiveBinding("state", function() {
    called <<- TRUE
    stop("unexpected read")
}, globalenv())
work <- function(i) {
    state <- new.env(parent = emptyenv())
    state$count <- i
    inc <- function() state$count <<- state$count + 1L
    inc()
    state$count
}
stopifnot(identical(mtlapply(1:4, work), as.list(2:5)), !called)
# A use before assignment, the right-hand side, and conditional definitions
# still require the outer binding. A local removal exposes it again.
outer <- 41L
stopifnot(identical(wait(background({
    earlier <- outer
    outer <- outer + 1L
    c(earlier, outer)
})), 41:42))
stopifnot(identical(wait(background({ if (FALSE) outer <- 0L; outer })), outer))
stopifnot(identical(wait(background({ outer <- 0L; rm(outer); outer })), outer))
stopifnot(identical(wait(first), 1L))
cat("Sequential private bindings and outer fallback passed\n")
