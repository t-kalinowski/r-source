# The unaltered R interpreter supplies the expected values, messages and calls.
args <- commandArgs(TRUE)
stopifnot(length(args) == 2L)
threaded <- args[[1L]] == "candidate"
options(warn = 2L, threads = 2L, width = 120L)
invisible(compiler::enableJIT(0L))
dll <- normalizePath(Sys.getenv("EXPECTED_LIBR"), mustWork = TRUE)
stopifnot(any(endsWith(readLines("/proc/self/maps"), dll)))
capture <- function(value) {
    warnings <- list()
    result <- tryCatch(withCallingHandlers(value, warning = function(cnd) {
        warnings[[length(warnings) + 1L]] <<-
            list(class(cnd), conditionMessage(cnd), conditionCall(cnd))
        invokeRestart("muffleWarning")
    }), error = function(cnd) list(class(cnd), conditionMessage(cnd), conditionCall(cnd)))
    list(result, warnings)
}

# Keep argument evaluation in the original frame during dispatch.
`[[.lazy_index` <- function(x, i, ...) list(substitute(i), unclass(x)[[2L]])
`[[.index_method` <- function(x, i, ...) list("method", i, unclass(x)[[i]])
as.list.index_method <- function(x, ...) x
values <- list(
    c(FALSE, TRUE, NA), 1:3, 1:3 + 0L, as.numeric(1:3), 1:3 + 0.25,
    1:3 * 1i, as.raw(1:3), c("abc", NA_character_, "def"), as.character(1:3),
    expression(a, b + 1, stop("unforced")), list(NULL, quote(y), quote(f(z))),
    structure(list(1:3, 4L, NULL), names = c("alpha", "b", "c")),
    matrix(1:6, nrow = 3L, dimnames = list(c("a", "b", "c"), c("a", "b"))),
    structure(1:3, other = "preserved"), structure(1:3, class = "index_method")
)
other <- list(NULL, integer(), list(), pairlist(1:2, beta = 3L),
              quote(f(x = a, 2L)), as.factor(letters[1:3]),
              structure(1:3, class = "lazy_index"), list2env(list(a = 3L)))
indices <- list(1L, 2L, 3L, 4L, 0L, -1L, NA_integer_, 1, 2.5, 2^32, -Inf,
                NA_real_, NaN, NULL, integer(0), TRUE, as.raw(1), "a", "b",
                "unknown", NA_character_, quote(b), c(1L, 1L),
                structure(2L, names = "i"), 1:2)

extract <- function(x, i) capture(x[[i]])
combinations <- function(x, ...) {
    list(capture(x[[1L]]), capture(x[[1L, 2L]]), capture(x[[1L, ]]),
         capture(x[[ignored = 2L]]), capture(x[[drop = FALSE]]),
         capture(x[[1L, drop = FALSE]]), capture(x[["a", exact = NA]]),
         capture(x[["a", exact = FALSE]]), capture(x[[1L, exact = TRUE]]),
         capture(x[[exact = TRUE]]), capture(x[[]]), capture(x[[...]]),
         capture(x[[..1]]), capture(.subset2(x, 1L)), capture(.subset2(x, ...)),
         capture(x[[identity(2L)]]), capture(x[[{ invisible(gc()); 1L }]]))
}
missing_index <- function(x, i) capture(x[[i]])
forward <- function(x, i) missing_index(x, i)
sides <- function() {
    calls <- character()
    tick <- function(name, value) {
        calls <<- c(calls, name)
        value
    }
    y <- list(1L, 2L, 3L)
    normal <- tick("x", y)[[tick("i", 2L)]]
    absent <- tick("x", y)[[tick("j", "none")]]
    forced <- capture(tick("x", y)[[tick("error", stop("index"))]])
    changed <- y[[{ y[[1L]] <- 42L; 1L }]]
    classed <- structure(y, class = "lazy_index")[[tick("unexpected", stop("index"))]]
    stopifnot(identical(calls, c("x", "i", "x", "j", "x", "error")),
              identical(changed, 1L), identical(y[[1L]], 42L))
    list(normal, absent, forced, changed, classed, calls, y)
}
local_index <- function() {
    `[[` <- function(x, i) list("masked", x, substitute(i))
    (1:3)[[stop("masked")]]
}
active <- function() {
    seen <- character()
    access <- function() x[[i]]
    makeActiveBinding("x", function() {
        seen <<- c(seen, "x")
        1:4
    }, environment())
    makeActiveBinding("i", function() {
        seen <<- c(seen, "i")
        2L
    }, environment())
    value <- access()
    # Include the complete invocation sequence in the stock comparison.
    stopifnot(identical(value, 2L))
    cat("Active binding order", paste(seen, collapse = ","), "\n")
    list(value, seen)
}
long <- function() {
    x <- seq_len(2^31 + 1)
    list(x[[1L]], x[[2^31 - 1]], x[[2^31]], x[[2^31 + 1]], capture(x[[2^31 + 2]]))
}
nested <- function() {
    y <- list(1:3, list(4:6, 7L))
    original <- y
    y[[2L]][[1L]][[2L]] <- 99L
    y[[2L]][[2L]] <- NULL
    list(y, original)
}

serial <- function(build) {
    get <- build(extract)
    batch <- build(combinations)
    all <- c(values, other)
    list(lapply(all, function(x) lapply(indices, function(i) get(x, i))),
         lapply(all, function(x) batch(x, 1L)),
         lapply(all, function(x) batch(x, 1L, 2L)),
         build(missing_index)(1:3), build(forward)(1:3),
         build(local_index)(), build(sides)(), build(active)(), build(long)(), build(nested)())
}
checks <- list(serial(identity), serial(compiler::cmpfun))

maps <- function(map, build) {
    callback <- build(function(x, extra, ignored) {
        list(x, substitute(x), extra, missing(ignored))
    })
    lapply(values, function(x) {
        forced <- 0L
        expected <- map(x, callback, extra = {
            forced <- forced + 1L
            47L
        }, ignored = stop("unused argument"))
        stopifnot(forced == 1L)
        expected
    })
}
reference <- list(maps(lapply, identity), maps(lapply, compiler::cmpfun))
if (threaded) {
    # A shared list can hold repeated references, including environments.
    shared <- new.env(parent = emptyenv())
    shared[["n"]] <- 7L
    x <- list(shared, shared, NULL)
    for (width in c(1L, 2L, 5L)) {
        options(threads = width)
        stopifnot(identical(reference,
                            list(maps(mtlapply, identity), maps(mtlapply, compiler::cmpfun))))
        result <- mtlapply(1:3, function(i) x[[i]])
        invisible(gc())
        stopifnot(identical(result, x), identical(result[[1L]], shared),
                  identical(result[[2L]][["n"]], 7L))
    }
}
saveRDS(list(checks, reference), args[[2L]], version = 3L, compress = FALSE)
cat("Verified indexing in", dll, "\n")
