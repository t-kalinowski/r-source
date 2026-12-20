options(threads = 1L, warn = 2)
e <- new.env(parent = emptyenv())
attr(e, "tag") <- 1L
for (change in list(function(x) attr(x, "tag") <- 2L,
                    function(x) attributes(x) <- NULL,
                    function(x) attributes(x) <- list(tag = 3L),
                    function(x) class(x) <- "changed")) {
    for (fn in list(change, compiler::cmpfun(change))) {
        a <- tryCatch(wait(background({ fn(e); TRUE })), error = identity)
        b <- tryCatch(wait(background({
            fn(stats:::.__NAMESPACE__.)
            TRUE
        })), error = identity)
        stopifnot(inherits(a, "error"), inherits(b, "error"),
                  grepl("cannot change attributes of a shared environment", conditionMessage(a), fixed = TRUE),
                  grepl("cannot change attributes of a shared environment", conditionMessage(b), fixed = TRUE))
    }
}
stopifnot(attr(e, "tag") == 1L,
          is.null(wait(background(attr(stats:::.__NAMESPACE__., "tag")))))
# Locking a private frame affects bindings, keeping ordinary R semantics
# for attributes. Returned private frames keep their attributes and locks.
local <- wait(background({
    private <- new.env(parent = emptyenv())
    lockEnvironment(private, bindings = TRUE)
    attr(private, "tag") <- 10L
    private
}))
stopifnot(environmentIsLocked(local), attr(local, "tag") == 10L)
attr(local, "tag") <- 11L
stopifnot(attr(local, "tag") == 11L)
cat("Environment attribute ownership passed\n")
