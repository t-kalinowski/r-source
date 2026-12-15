options(threads = 2L, warn = 2)

# Literal names in base lookup calls have the same submission-time
# semantics as names that appear directly in the expression.
offset <- 7L
value <- 10L
add <- function(x) x + offset
f <- background(list(
    get("value"),
    get0("offset", ifnotfound = -1L),
    exists("offset"),
    do.call("add", list(5L))
))
offset <- value <- 0L
stopifnot(identical(wait(f), list(10L, 7L, TRUE, 12L)))
one <- 1L
two <- 2L
stopifnot(identical(wait(background(mget(c("one", "two"), inherits = TRUE))),
                    list(one = 1L, two = 2L)))
square <- function(x) x * x
square_in <- function(square) background(get("square", mode = "function")(3L))
apply_square <- function(square) do.call("square", list(3L))
stopifnot(identical(wait(square_in(42L)), 9L),
          identical(wait(background(apply_square(42L))), 9L))

# Capturing a promise by name cannot force its caller-side copy.
delayedAssign("source_value", {
    if (!environmentIsLocked(environment())) stop("forced on the caller")
    99L
})
use <- function(i) get("source_value") + i
stopifnot(identical(mtlapply(1:3, use), as.list(100:102)))

# Explicit environments, masked operators, quoted data and local bindings
# do not request access to a same-named active binding on the caller.
forced <- FALSE
makeActiveBinding("trap", function() {
    forced <<- TRUE
    0L
}, globalenv())
e <- list2env(list(trap = 3L), parent = emptyenv())
shadow <- function(get) get("trap")
stopifnot(identical(wait(background(get("trap", envir = e))), 3L),
          identical(wait(background(shadow(identity))), "trap"),
          identical(wait(background(quote(get("trap")))), quote(get("trap"))),
          !wait(background(exists("trap", inherits = FALSE))),
          identical(wait(background({ trap <- 4L; get("trap") })), 4L))
err <- tryCatch(background(get("trap")), error = conditionMessage)
stopifnot(grepl("active binding", err), !forced)
cat("Literal lookups, delayed bindings, explicit frames and shadowing passed\n")
