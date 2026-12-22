library(threadpolicy)
options(warn = 2L, threads = 5L, threads.native = "concurrent")
lib <- dyn.load(Sys.getenv("STUDY_COUNTS"))
begin <- getNativeSymbolInfo("refcount_start", lib)$address
end <- getNativeSymbolInfo("refcount_end", lib)$address
make_values <- function(n) {
    x <- vector("list", n)
    for (i in seq_along(x)) x[[i]] <- rep.int(i, 4L)
    x
}
probe <- compiler::cmpfun(function(i, x) all(native_shared_elements(x)))
indices <- 1:5
inspect <- function(values, n) {
    .Call(begin)
    if (n == 1L) ok <- wait(background(probe, 1L, values))
    else ok <- all(unlist(mtlapply(indices, probe, values)))
    tally <- .Call(end)
    stopifnot(ok, all(native_shared_elements(values)))
    tally
}
cases <- list()
for (n in c(1L, 5L)) {
    invisible(inspect(make_values(8L), n))
    values <- make_values(65536L)
    stopifnot(!any(native_shared_elements(values)))
    for (pass in 1:3)
        cases[[length(cases) + 1L]] <- c(n, pass, inspect(values, n))
}
data <- as.data.frame(do.call(rbind, cases))
names(data) <- c("width", "pass", "unmarked", "main_inc", "main_dec", "main_retry",
                 "shared", "worker_inc", "worker_dec", "worker_retry")
print(data)
write.csv(data, "repeat.csv", row.names = FALSE)
