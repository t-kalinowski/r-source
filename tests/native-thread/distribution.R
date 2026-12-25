# Run in the installed R, including the image's default interactive launcher.
options(warn = 2, threads = 4L)
stopifnot(R.home() == "/opt/R/4.6.2-threads/lib/R",
          getRversion() == "4.6.2",
          thread_info()$backend == "linux-glibc",
          capabilities("profmem"), capabilities("tcltk"),
          is.na(capabilities("X11", Xchk = FALSE)), # compiled, display untested
          "UTC" %in% OlsonNames(),
          length(help("background", package = "base")) == 1L)

recommended <- installed.packages(lib.loc = .Library, priority = "recommended")
stopifnot(nrow(recommended) == 15L,
          all(vapply(rownames(recommended), requireNamespace, logical(1), quietly = TRUE)))

grid <- vignette("grid", package = "grid")
stopifnot(grid$Title == "Introduction to grid",
          all(file.exists(file.path(grid$Dir, "doc", c(grid$File, grid$PDF, grid$R)))))

x <- rep(1, 1e6)
original <- tracemem(x)
ready <- FALSE
job <- background(function(input) {
    while (!ready) {}
    sum(input)
}, x)
x[1] <- 10
ready <- TRUE
stopifnot(tracemem(x) != original, wait(job) == 1000000, sum(x) == 1000009,
          wait(then(job, sqrt)) == 1000)
untracemem(x)

out <- new.env(parent = emptyenv())
job <- background({
    values <- 1:4
    out$result <- list(values = values, path = file.path("results", "test"))
    out$read <- function() values
    values <- values + 1L
    options(threads.example = out)
})
previous <- wait(job)
stopifnot(identical(getOption("threads.example"), out),
          identical(out$result, list(values = 1:4, path = "results/test")),
          identical(out$read(), 2:5))
options(previous)

minutes <- faithful$waiting
resample <- function(i) {
    set.seed(i)
    mean(sample(minutes, replace = TRUE))
}
means <- mtlapply(1:200, resample)
stopifnot(identical(means, lapply(1:200, resample)),
          thread_info()$workers == 4L,
          identical(wait(then(background(6L), function(x) x * 7L)), 42L))

# The installed launchers must also support a child and its continuation
# when the caller occupies the only available slot.
options(threads = 1L)
parent <- background({
    x <- 40L
    child <- background(identity, x)
    x <- 2L
    wait(then(child, function(value) value + x))
})
stopifnot(identical(wait(parent), 42L))
cat("Installed R passed the native thread checks.\n")
