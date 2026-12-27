options(threads = 1L, warn = 2)

# Even the first named call on a pool thread should only need its
# lexical lookups. Matching primitive arguments needs no new symbols.
log2_named <- compiler::cmpfun(function(y) log(base = 2, x = y))
for (i in 1:2) {
    job <- background(log2_named, 4)
    stopifnot(identical(wait(job), 2))
    info <- thread_info(job)
    stopifnot(info[["requests"]] == info[["lookups"]])
}
options(threads = 3L)

# Count a completed future once, even after a second wait. A write to
# a shared environment always needs the session, regardless of timing.
totals <- function() unlist(thread_info()[c("requests", "session_requests")])

# Reading an already shared binding needs no session work, including
# when another worker of the same map finishes.
payload <- list(x = 1:20, y = "unchanged")
read_payload <- function(i) payload
expected <- rep(list(payload), 200L)
stopifnot(identical(mtlapply(1:200, read_payload), expected))
before <- totals()
stopifnot(identical(mtlapply(1:200, read_payload), expected))
cost <- totals() - before
stopifnot(cost[["requests"]] >= 200, cost[["session_requests"]] == 0)

# A replacement is read from the current binding even on the first
# lookup. A later replacement in the session must leave the result alone.
payload <- list(x = rep.int(7L, 20L), y = "new")
before <- totals()
fresh <- mtlapply(1:200, read_payload)
cost <- totals() - before
payload$x[1] <- 0L
invisible(gc())
stopifnot(identical(fresh, rep(list(list(x = rep.int(7L, 20L), y = "new")), 200L)),
          cost[["session_requests"]] == 0)

record <- function(box) {
    box$value <- 42L
    box$value
}
before <- totals()
box <- new.env()
job <- background(record, box)
stopifnot(identical(wait(job), 42L), identical(wait(job), box$value))
cost <- thread_info(job)[c("requests", "session_requests")]
stopifnot(identical(totals() - before, cost),
          cost[["requests"]] >= cost[["session_requests"]],
          cost[["session_requests"]] >= 1)

# Maps have no future to inspect. Their workers contribute to the same totals.
before <- totals()
boxes <- lapply(1:32, function(i) new.env())
stopifnot(identical(mtlapply(boxes, record), rep(list(42L), length(boxes))))
cost <- totals() - before
stopifnot(cost[["requests"]] >= cost[["session_requests"]],
          cost[["session_requests"]] >= length(boxes))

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
update <- background({ e <- globalenv(); e$answer <- 12L })
stopifnot(identical(wait(update), 12L), identical(answer, 12L))

# missing() follows the actual argument through a promise chain. It must
# not force anything, even when the chain continues in the caller.
probe <- function(i, x, y = 1L) {
    inner <- function(a) missing(a)
    c(missing(x), inner(x), missing(y))
}
for (fn in list(probe, compiler::cmpfun(probe))) {
    stopifnot(identical(wait(background(fn, 1L)), fn(1L)),
              identical(wait(background(fn, 1L, quote(unbound))), fn(1L, 2L)),
              identical(mtlapply(1:15, fn, 2L), lapply(1:15, fn, 2L)))
}
forward <- function(a) mtlapply(1:7, probe, a)
stopifnot(identical(forward(), lapply(1:7, probe)),
          identical(forward(2L), lapply(1:7, probe, 2L)))
factory <- function(...) function() probe(1L, ...)
called <- FALSE
read <- factory({ called <<- TRUE; 3L })
stopifnot(identical(wait(background(read)), read()), !called)

# The child's closure shares this frame before missing() inspects its
# arguments. A default is missing here, but present when forwarded.
shared <- function(i, x, y = stop("unused"), ...) {
    child <- background(i)
    inner <- function(a) missing(a)
    flags <- c(missing(i), missing(x), missing(y), inner(x), inner(y),
               missing(..1), missing(..2),
               tryCatch(missing(absent), error = function(e) TRUE))
    list(wait(child), flags)
}
for (fn in list(shared, compiler::cmpfun(shared))) {
    actual <- wait(background(fn(1L, , , stop("unused"))))
    expected <- c(FALSE, TRUE, TRUE, TRUE, FALSE, FALSE, TRUE, TRUE)
    stopifnot(identical(actual, list(1L, expected)))
}

# Dynamic calls and namespace-qualified primitives use the same worker
# evaluator and the same restrictions as calls written in the function.
length.item <- function(x) 3L
item <- structure(5L, class = "item")
dynamic <- function(i) {
    x <- i + 1L
    list(seq_along(list(i)), seq_along(item), base::sum(i, x),
         call("list", value = x, expr = quote(x + 1L), data = item),
         eval(call("+", quote(x), 1L)),
         do.call("+", list(quote(x), 1L)),
         do.call(identity, list(quote(x)), quote = TRUE))
}
for (fn in list(dynamic, compiler::cmpfun(dynamic)))
    stopifnot(identical(mtlapply(1:18, fn), lapply(1:18, fn)))
med <- stats::median
stopifnot(identical(wait(background(stats::median)), med),
          identical(wait(background(stats:::median.default)), stats:::median.default),
          identical(wait(background(as.call, quote(f(x)))), quote(f(x))))
old <- getOption("digits")
previous <- wait(background(do.call(base::options, list(digits = 4L))))
absent <- tryCatch(wait(background(unloadedThreadPackage::run())), error = conditionMessage)
stopifnot(identical(previous, list(digits = old)), identical(getOption("digits"), 4L),
          identical(absent, tryCatch(unloadedThreadPackage::run(), error = conditionMessage)),
          !"unloadedThreadPackage" %in% loadedNamespaces())
options(previous)
registry <- function() list(isNamespaceLoaded("stats"),
                            isNamespaceLoaded("unloadedThreadPackage"),
                            loadedNamespaces())
stopifnot(identical(wait(background(registry)), registry()))
cat("Direct call frames, dynamic calls, namespace lookup and visibility passed\n")
