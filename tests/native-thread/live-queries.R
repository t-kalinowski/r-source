options(threads = 4L, warn = 2)

# A partial match in a borrowed list is a read, even when a later
# element matches exactly or a second partial match makes it ambiguous.
rows <- list(list(longer = 1:3), list(longer = 1:3, long = 4L),
             list(longer = 1:3, longest = 5L))
read <- function(row) row$long
for (fun in list(read, compiler::cmpfun(read))) {
    before <- thread_info()$exclusive_jobs
    stopifnot(identical(mtlapply(rows, fun), list(1:3, 4L, NULL)),
              thread_info()$exclusive_jobs == before)
}
job <- background({
    local <- rows[[1L]]
    local$long[1L] <- 7L
    local
})
stopifnot(identical(wait(job), list(longer = 1:3, long = c(7L, 2:3))),
          identical(rows[[1L]], list(longer = 1:3)))

# A package can inspect its surroundings and transform data without taking
# the session away from other interpreters.
paths <- function() {
    here <- getwd()
    files <- c(here, "~/.", file.path(here, "absent-native-thread-test"), NA)
    list(here, normalizePath(here), file.exists(files), dir.exists(files),
         file.access(files), tempdir(), interactive(), R.Version(),
         Sys.getenv(c("HOME", "R_HOME", "R_WORKER_DOES_NOT_EXIST"), unset = NA))
}
inspect <- function() {
    e <- new.env(parent = emptyenv())
    parent.env(e) <- asNamespace("stats")
    list(environmentName(topenv(e)), environmentName(.GlobalEnv),
         identical(parent.env(e), asNamespace("stats")),
         formals(args(mean)), all.names(quote(sqrt(x) + y)))
}
encode <- function() {
    x <- "abc"
    b <- charToRaw(x)
    list(rawToChar(b), rawToChar(b, multiple = TRUE), validUTF8(x),
         validEnc(x), rawShift(b, 1L), packBits(rawToBits(b)),
         intToBits(42L), numToBits(-1), bitwXor(1:4, 2L))
}
compute <- function() {
    x <- c(1.25, -2.5, NA_real_)
    list(trunc(x), range(x, na.rm = TRUE), which.min(x), which.max(x),
         backsolve(diag(2L), 1:2), numeric_version("1.2.3") < "1.3")
}
for (f in list(paths, inspect, encode, compute)) {
    expected <- f()
    for (fun in list(f, compiler::cmpfun(f))) {
        job <- background(fun())
        stopifnot(identical(wait(job), expected),
                  thread_info(job)[["exclusive"]] == 0)
        n <- thread_info()$exclusive_jobs
        results <- mtlapply(1:12, function(i) fun())
        stopifnot(identical(results, rep(list(expected), 12L)),
                  thread_info()$exclusive_jobs == n)
    }
}

# Reparenting an environment that is already shared must publish its new
# parent before other threads can follow the link.
child <- new.env(parent = emptyenv())
invisible(wait(background({
    e <- new.env(parent = emptyenv())
    e$x <- 42L
    parent.env(child) <- e
    NULL
})))
invisible(gc())
stopifnot(identical(get("x", child), 42L))

# R's process environment is shared. Alternate replacements with named
# reads while a worker also interns the returned strings.
run <- function() {
    key <- "R_THREAD_GETENV_PROBE"
    old <- Sys.getenv(key, unset = NA)
    on.exit(if (is.na(old)) Sys.unsetenv(key) else Sys.setenv(R_THREAD_GETENV_PROBE = old))
    state <- new.env()
    Sys.setenv(R_THREAD_GETENV_PROBE = "start")
    job <- background({
        state$ready <- TRUE
        while (is.null(state$done))
            stopifnot(Sys.getenv(key) %in% c("start", "reading", "writing"))
        Sys.getenv(key)
    })
    while (is.null(state$ready)) thread_poll()
    for (i in 1:50) {
        Sys.setenv(R_THREAD_GETENV_PROBE = "reading")
        Sys.setenv(R_THREAD_GETENV_PROBE = "writing")
    }
    state$done <- TRUE
    stopifnot(identical(wait(job), "writing"), thread_info(job)[["exclusive"]] == 0)
}
run()
cat("Read-only queries, private environments and vector operations passed\n")
