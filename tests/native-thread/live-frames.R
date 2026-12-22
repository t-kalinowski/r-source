options(threads = 3L, keep.source = TRUE, warn = 2)
invisible(compiler::enableJIT(0))

# A nested call can inspect its actual worker frame and match its
# arguments without forcing dots. Keep source locations in bytecode.
inspect <- function(value, ...) {
    list(sys.call(), match.call(), match.call(expand.dots = FALSE), value,
         sys.frame(sys.parent())$x, environment(sys.function()))
}
caller <- compiler::cmpfun(function(x) {
    inspect(val = x + 1L, extra = stop("unused"))
})
expected <- caller(1L)
stopifnot(!is.null(attr(expected[[1L]], "srcref")))
jobs <- lapply(1:6, function(i) background(caller, 1L))
invisible(gc())
for (job in jobs) {
    value <- wait(job)
    stopifnot(identical(value, expected), thread_info(job)[["bytecode"]] > 0)
}

# The call stack stops at the job. The session's calling function and
# the local variable inside it must not be visible.
frames <- function() list(sys.nframe(), sys.parents(), sys.frame(0L))
outside <- function() {
    unused <- "caller"
    wait(background(frames))
}
stopifnot(identical(outside(), list(1L, 0L, globalenv())))

# Finalizers install a fresh top-level context for the session. A worker
# walking its own frames must never read that context, even transiently.
gate <- new.env(parent = emptyenv())
walk <- function() {
    gate$ready <- TRUE
    repeat {
        if (sys.nframe() != 1L || !identical(sys.frame(0L), globalenv())) return(FALSE)
        if (isTRUE(gate$done)) return(TRUE)
    }
}
job <- background(walk)
while (!isTRUE(gate$ready)) {}
reg.finalizer(new.env(), function(e) gate$done <- TRUE)
invisible(gc())
stopifnot(isTRUE(gate$done), isTRUE(wait(job)), thread_info(job)[["exclusive"]] == 0)

# rm() matches the original call with unexpanded dots, then uses vapply.
removed <- 42L
erase <- function(i) {
    removed <- i
    another <- i + 1L
    rm(removed, "another")
    list(removed, exists("another", inherits = FALSE))
}
stopifnot(identical(mtlapply(1:12, erase), rep(list(list(42L, FALSE)), 12L)))
f <- function(x) vapply(x, function(i) c(a = i, b = i + 1L), c(a = 0L, b = 0L))
x <- list(a = 1L, b = 2L)
stopifnot(identical(wait(background(f, x)), f(x)),
          identical(wait(background(as.vector(x))), x),
          identical(wait(background(as.name("a"))), quote(a)),
          is.null(wait(background(rm(removed, envir = globalenv())))),
          !exists("removed", globalenv(), inherits = FALSE))
cat("Worker frame inspection, compiled source locations and matched calls passed\n")
