options(threads.direct = TRUE, threads = 3L, warn = 2)

build <- function(i) {
    local <- new.env(parent = emptyenv())
    local$count <- i
    inc <- function() local$count <<- local$count + 1L
    called <- withVisible(inc())
    list(called, c(first = i, NULL, last = local$count),
         c(label = "entry", list(value = i), recursive = TRUE),
         baseenv(), globalenv(), emptyenv())
}
for (fn in list(build, compiler::cmpfun(build))) {
    stopifnot(identical(mtlapply(1:24, fn), lapply(1:24, fn)),
              identical(wait(background(fn, 42L)), fn(42L)))
}
read_caller <- function() parent.frame()
caller <- function(i) {
    e <- read_caller()
    e$n <- i
    n
}
stopifnot(identical(mtlapply(1:24, caller), as.list(1:24)))
job <- background(invisible(17L))
invisible(wait(job))
stopifnot(identical(wait(background(withVisible(wait(job)))),
                    withVisible(invisible(17L))))
denied <- background({ e <- globalenv(); e$unauthorized <- 12L })
stopifnot(inherits(tryCatch(wait(denied), error = identity), "thread_error"),
          !exists("unauthorized", globalenv()))

# missing() follows the actual argument through a promise chain. It must
# not force anything, even when the chain continues in the caller.
probe <- function(i, x, y = 1L) {
    inner <- function(a) missing(a)
    c(missing(x), inner(x), missing(y))
}
for (fn in list(probe, compiler::cmpfun(probe))) {
    stopifnot(identical(wait(background(fn, 1L)), fn(1L)),
              identical(wait(background(fn, 1L, quote(unbound))), fn(1L, 2L)),
              identical(mtlapply(1:15, fn, stop("unused")), lapply(1:15, fn, stop("unused"))))
}
forward <- function(a) mtlapply(1:7, probe, a)
stopifnot(identical(forward(), lapply(1:7, probe)),
          identical(forward(stop("unused")), lapply(1:7, probe, stop("unused"))))
factory <- function(...) function() probe(1L, ...)
called <- FALSE
read <- factory({ called <<- TRUE; 3L })
stopifnot(identical(wait(background(read)), read()), !called)
cat("Direct call frames, vector assembly and visibility passed\n")
