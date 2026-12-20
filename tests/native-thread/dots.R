options(threads = 2L, warn = 2)

# These expressions refer to ... without spelling it as a standalone
# symbol. Each kind of access must request the same lexical binding.
first <- function(...) { force(..1); background(..1) }
index <- function(...) { force(..2); background(...elt(2L)) }
count <- function(...) background(...length())
labels <- function(...) background(...names())
lookup <- function(...) { force(..1); mtlapply(1:3, function(i) i + ..1) }
factory <- function(...) background(function(i) ..1 + i)
for (compile in list(identity, compiler::cmpfun)) {
    x <- 40L
    job <- compile(first)(x, stop("unused"))
    x <- 0L
    stopifnot(identical(wait(job), 40L),
              identical(wait(compile(index)(stop("unused"), 42L)), 42L),
              identical(wait(compile(count)()), 0L),
              identical(wait(compile(count)(stop("unused"), 1L)), 2L),
              identical(wait(compile(labels)(left = 1L, 2L)), c("left", "")),
              identical(compile(lookup)(40L), as.list(41:43)),
              identical(wait(compile(factory)(40L))(2L), 42L))
}

# A worker cannot force a user promise in its parent. A private dots
# argument can be forced exactly once without touching the outer dots.
seen <- FALSE
use_twice <- function(...) background(identical(..1, ...elt(1L)))
job <- use_twice({ seen <<- TRUE; new.env() })
failure <- tryCatch(wait(job), thread_error = identity)
stopifnot(inherits(failure, "thread_error"),
          grepl("shared promise", conditionMessage(failure)), !seen)
check <- function(...) identical(..1, ...elt(1L))
stopifnot(wait(background(check(new.env()))))
inner <- function(...) background((function(...) ..1 + ...length())(2L))
con <- stdout()
stopifnot(identical(wait(inner(con)), 3L))
bad <- tryCatch(wait(background((function(...) ..2)(1L))), error = identity)
background_value <- background(42L)
stopifnot(inherits(bad, "thread_error"),
          identical(wait(first(wait(background_value))), 42L))
cat("Lexical dots, private promises and nested variadic functions passed\n")
