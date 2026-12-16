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
cat("Direct call frames, vector assembly and visibility passed\n")
