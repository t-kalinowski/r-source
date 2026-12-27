# Exercise publication through the public R interface.
dll <- normalizePath(Sys.getenv("EXPECTED_LIBR"), mustWork = TRUE)
stopifnot(any(endsWith(readLines("/proc/self/maps"), dll)))
options(threads = 2L, warn = 2L)
invisible(compiler::enableJIT(0L))

# An active child holds the frame while the session forces x. Collect
# before allocation so an older promise can receive a younger value.
publish <- function(kind, x = {
    gate$count <- gate$count + 1L
    invisible(gc())
    switch(kind,
        integer = k + 2L,
        double = k + 2.5,
        logical = k > 2L,
        object = list(gate, c(k, k + 2L)))
}) {
    k <- 40L
    gate <- new.env(parent = emptyenv())
    gate$count <- 0L
    gate$ready <- gate$go <- FALSE
    read <- function() {
        gate$ready <- TRUE
        while (!gate$go) {}
        list(x, x)
    }
    child <- background(read)
    while (!gate$ready && !resolved(child)) thread_poll()
    stopifnot(gate$ready, gate$count == 0L)
    first <- x
    gate$go <- TRUE
    reads <- wait(child)
    invisible(gc())
    expected <- switch(kind, integer = 42L, double = 42.5,
                       logical = TRUE, object = list(gate, c(40L, 42L)))
    stopifnot(identical(first, expected), identical(reads, list(expected, expected)),
              identical(x, expected), gate$count == 1L)
    if (kind == "object") {
        reads[[1L]][[2L]][1L] <- -1L
        stopifnot(identical(reads[[2L]], expected), identical(x, expected))
    }
}

# A worker starts evaluating a private default and publishes its frame
# mid-force. The interrupted first attempt must remain retryable. The
# next reader must see the same cached result even after the job exits.
retry <- function(x = {
    n <- n + 1L
    if (n == 1L) {
        wait(background(0L))
        stop("interrupted")
    }
    list(new.env(parent = emptyenv()), n)
}) {
    n <- 0L
    first <- tryCatch(x, error = conditionMessage)
    value <- suppressWarnings(x)
    read <- function() list(x, n)
    list(first, value, read)
}

for (compile in list(identity, compiler::cmpfun)) {
    fn <- compile(publish)
    for (kind in c("integer", "double", "logical", "object")) fn(kind)
    task <- compile(retry)
    out <- wait(background(task))
    invisible(gc())
    read <- out[[3L]]
    stopifnot(identical(out[[1L]], "interrupted"), out[[2L]][[2L]] == 2L,
              identical(read(), list(out[[2L]], 2L)),
              identical(wait(background(read)), list(out[[2L]], 2L)),
              thread_info()$pending == 0L)
}
cat("Verified session publication, shared retry, retained results and aliases.\n")
