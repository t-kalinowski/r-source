options(threads = 2L, warn = 2L)
stopifnot(identical(wait(background(42L)), 42L))
kind <- commandArgs(TRUE)[[1L]]
target <- new.env(parent = emptyenv())
target$x <- 42L
cells_per_mb <- 1048576 / 8

check_error <- function(message, token = "mem.maxVSize()") {
    stopifnot(is.character(message), length(message) == 1L,
              grepl(token, message, fixed = TRUE))
}

# The default's frame escapes before its value does. A failed attempt
# must leave x unforced so the session can try again with fewer cells.
force_frame <- function(x = {
    target$frame <- environment()
    target$attempts <- target$attempts + 1L
    numeric(target$n)
}) {
    tryCatch(x, error = conditionMessage)
}
if (kind == "compiled") force_frame <- compiler::cmpfun(force_frame)

# A nested map's owner can be asked to deliver a value or an error
# while waiting for the child. Neither can carry an oversized payload.
read_argument <- function(i, y) {
    child <- background(tryCatch(y, error = conditionMessage))
    tryCatch(wait(child), error = conditionMessage)
}

if (kind == "node") {
    report <- gc()
    limit <- report["Ncells", "gc trigger"]
    stopifnot(mem.maxNSize(limit) == limit)
    cells <- as.integer(limit - report["Ncells", "used"] + 10000L)
    job <- background({
        x <- NULL
        for (i in seq_len(cells)) x <- list(x)
        tryCatch({target$x <- x; NULL}, error = conditionMessage)
    })
    check_error(wait(job), "mem.maxNSize()")
    stopifnot(identical(target$x, 42L), gc()["Ncells", "gc trigger"] <= limit)
} else if (kind == "old") {
    dead <- numeric(16 * cells_per_mb)
    invisible(gc())
    report <- gc()
    limit <- ceiling(report["Vcells", "gc trigger"] / cells_per_mb)
    cells <- as.integer((limit + 8) * cells_per_mb - report["Vcells", "used"])
    stopifnot(mem.maxVSize(limit) == limit)
    young <- numeric(2 * cells_per_mb)
    rm(dead, young)
    job <- background({ target$x <- numeric(cells); TRUE })
    stopifnot(identical(wait(job), TRUE), length(target$x) == cells,
              target$x[[cells]] == 0)
} else if (kind == "map") {
    # Either writer can publish first. Only one of the two vectors fits.
    limit <- ceiling(gc()["Vcells", "gc trigger"] / cells_per_mb)
    stopifnot(mem.maxVSize(limit) == limit)
    cells <- as.integer((limit / 2 + 4) * cells_per_mb)
    keys <- c("first", "second")
    outcome <- unlist(mtlapply(keys, function(key) {
        tryCatch({
            target[[key]] <- numeric(cells)
            "ok"
        }, error = conditionMessage)
    }))
    success <- outcome == "ok"
    stopifnot(length(outcome) == 2L, sum(success) == 1L,
              length(target[[keys[success]]]) == cells,
              !exists(keys[!success], target, inherits = FALSE))
    check_error(outcome[!success])
} else {
    report <- gc()
    limit <- ceiling(report["Vcells", "gc trigger"] / cells_per_mb)
    stopifnot(mem.maxVSize(limit) == limit)
    cells <- as.integer((limit + 8) * cells_per_mb)
    target$n <- cells
    target$attempts <- 0L
    value <- 42L
    options(thread.test = 42L)
    job <- switch(kind,
        set = background(tryCatch({value <<- numeric(cells); NULL}, error = conditionMessage)),
        options = background(tryCatch(options(thread.test = numeric(cells)), error = conditionMessage)),
        submit = background(tryCatch(background(length, numeric(cells)), error = conditionMessage)),
        then = {
            prior <- background(42L)
            stopifnot(identical(wait(prior), 42L))
            background(tryCatch(then(prior, list, numeric(cells)), error = conditionMessage))
        },
        promise = , compiled = background(force_frame),
        cycle = background({
            x <- new.env(parent = emptyenv())
            x$self <- x
            x$big <- numeric(cells)
            result <- tryCatch({target$graph <- x; NULL}, error = conditionMessage)
            stopifnot(is.null(target$graph))
            x$big <- NULL
            x$small <- 47L
            target$graph <- x
            result
        }),
        lazy = background(mtlapply(1L, read_argument, y = numeric(cells))[[1L]]),
        payload = background(mtlapply(1L, read_argument, y = {
            stop(errorCondition("large argument", payload = numeric(cells)))
        })[[1L]]),
        pressure = {
            ballast <- numeric((limit - 2) * cells_per_mb - report["Vcells", "used"])
            cells <- as.integer(4 * cells_per_mb)
            background(tryCatch({target$x <- numeric(cells); NULL}, error = conditionMessage))
        },
        stop("unknown scenario"))
    check_error(wait(job))
    stopifnot(identical(value, 42L), identical(target$x, 42L),
              identical(getOption("thread.test"), 42L))
    if (kind %in% c("promise", "compiled")) {
        stopifnot(identical(target$attempts, 1L))
        target$n <- 1L
        stopifnot(identical(suppressWarnings(target$frame$x), numeric(1L)),
                  identical(target$attempts, 2L))
    }
    if (kind == "cycle")
        stopifnot(identical(target$graph$self, target$graph),
                  identical(target$graph$small, 47L), is.null(target$graph$big))
}
if (kind != "node") stopifnot(gc()["Vcells", "gc trigger"] <= limit * cells_per_mb)
stopifnot(identical(wait(background(42L)), 42L))
cat("PASS share-", kind, "\n", sep = "")
