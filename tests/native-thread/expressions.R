options(threads = 2L, warn = 2)
pass <- function(x) cat("PASS:", x, "\n")

y <- 10
quote <- function(x) x
stopifnot(identical(wait(background(quote(y))), 10))
rm(quote)
q <- quote
y <- background(1)
stopifnot(identical(wait(background(q(y))), as.name("y")))
rm(q, y)
y <- 23
stopifnot(identical(wait(background({
    quote <- function(x) x
    quote(y)
})), 23))
fun <- function(quote) quote(y)
stopifnot(identical(wait(background(fun(function(z) z))), 23))
pass("primitive alias, rebound operator, local and formal operator shadow")

e2 <- new.env(parent = baseenv())
e2$f <- function(x) x + 1
environment(e2$f) <- e2
e1 <- new.env(parent = e2)
e1$f <- 7
stopifnot(identical(wait(background(f(10), envir = e1)), 11))
f <- function(x) x + 3
g <- function(f) f(5)
stopifnot(identical(wait(background(g(1))), 8))
pass("function lookup skips data bindings and nonfunction formals")

lazy <- function(x) background(function(y) y + 1, x)
stopifnot(identical(wait(lazy(40)), 41))
x <- numeric(10000)
x[] <- seq_along(x)
original <- x
pending <- background(identity, x)
x[1] <- 999
stopifnot(identical(wait(pending), original), identical(x[1], 999))
z <- list(a = matrix(as.numeric(1:12), 3), b = c("hello", NA_character_))
stopifnot(identical(wait(background(z)), z))
pass("explicit argument, shared input copy-on-modify, matrix and string metadata")

ee <- new.env(parent = baseenv())
ee$x <- 1
ee$self <- ee
attr(ee, "label") <- "tag"
attr(ee, "self") <- ee
stopifnot(identical(wait(background(list(
    attr(ee, "label"), identical(attr(ee, "self"), ee),
    identical(ee$self, ee)
))), list("tag", TRUE, TRUE)))
update <- background(ee$x <- 9)
stopifnot(identical(wait(update), 9), identical(ee$x, 9))
out <- wait(background({
    u <- new.env(parent = emptyenv())
    u$n <- 1
    u$self <- u
    attr(u, "label") <- "z"
    u
}))
stopifnot(identical(attr(out, "label"), "z"), identical(out$self, out))
out$n <- 2
stopifnot(identical(out$self$n, 2))
stateful <- wait(background({
    count <- 0
    function() {
        count <<- count + 1
        count
    }
}))
stopifnot(identical(stateful(), 1), identical(stateful(), 2))
pass("environment attributes, aliases, cycles and mutable returned state")

ff <- eval(parse(text = paste(
    "function(n) { s <- 0;",
    "for (i in seq_len(n)) s <- s + i; s }"
), keep.source = TRUE))
fp <- compiler::cmpfun(ff)
stopifnot(identical(wait(background(fp(1000))), fp(1000)))
fc <- wait(background({ fp }))
stopifnot(identical(fc, fp), identical(fc(1000), fp(1000)))
pass("compiled function and compiler source metadata")

cx <- structure(1, class = "application_class")
stopifnot(identical(wait(background(cx)), cx),
          identical(wait(background(.GlobalEnv$y)), y),
          identical(wait(background(quote(.GlobalEnv))), as.name(".GlobalEnv")),
          identical(wait(background(globalenv())), globalenv()))
pass("class and global scope identity")

for (iteration in seq_len(4)) {
    pending <- background({
        v <- numeric(10000)
        for (k in seq_len(3)) {
            v[] <- k
            gc()
        }
        v
    })
    v <- wait(pending)
    stopifnot(length(v) == 10000, all(v == 3))
    rm(pending, v)
    gc()
}
pass("repeated independent worker GC and transferred result lifetime")
cat("All expression checks passed.\n")
