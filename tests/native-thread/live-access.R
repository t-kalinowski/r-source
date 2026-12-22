options(threads = 1L, warn = 2)

# VectorAssign can warn after deciding to write in place. Even the first
# submission in the process must not lend the old value to a new reader.
echo <- function(v) v
x <- c(1, 2, 3)
problem <- tryCatch(withCallingHandlers(
    x[1:3] <- c(7, 8),
    warning = function(w) {
        stopifnot(identical(x, c(1, 2, 3)))
        background(echo, x)
        invokeRestart("muffleWarning")
    }
), error = identity)
stopifnot(inherits(problem, "error"),
          grepl("in-place", conditionMessage(problem), fixed = TRUE),
          thread_info()$workers == 0L)
first <- background(echo, 4L)
stopifnot(identical(wait(first), 4L))

# A handler that catches an inner error is still inside the write.
# Neither waiting for queued work nor granting another borrow is safe.
# FIFO order keeps later jobs queued. Have the only worker request
# status from the session so it parks while the session is busy.
spin <- function() repeat { resolved(first) }
block <- background(spin)
queued <- background(echo, 5L)
stopifnot(thread_status(queued) == "queued")
x <- c(1, 2, 3)
withCallingHandlers(x[1:3] <- c(7, 8), warning = function(w) {
    for (action in list(function() wait(queued),
                        function() wait_any(list(queued)),
                        function() background({ x }),
                        function() background(echo, x))) {
        problem <- tryCatch(action(), error = identity)
        stopifnot(inherits(problem, "error"),
                  grepl("in-place", conditionMessage(problem), fixed = TRUE))
    }
    invokeRestart("muffleWarning")
})
stopifnot(cancel(block), identical(wait(queued), 5L),
          identical(wait(background(echo, x)), c(7, 8, 7)))

# Warnings from the other default replacement paths can re-enter R too.
options(check.bounds = TRUE)
for (op in c("[[", "$")) {
    x <- c(1, 2)
    problem <- tryCatch(withCallingHandlers({
        if (op == "[[") x[[3L]] <- 3 else x$y <- 3
    }, warning = function(w) {
        background(echo, x)
        invokeRestart("muffleWarning")
    }), error = identity)
    stopifnot(inherits(problem, "error"),
              grepl("in-place", conditionMessage(problem), fixed = TRUE))
}
options(check.bounds = FALSE)

# Attribute coercion can run user code after choosing an in-place target.
# Hold the worker so no scheduling order can hide a newly granted borrow.
block <- background(spin)
as.character.labels <- function(x, ...) {
    late <<- background(echo, current)
    c("a", "b", "c")
}
for (field in c("names", "dim", "attr")) {
    current <- c(1, 2, 3)
    late <- NULL
    problem <- tryCatch(withCallingHandlers({
        if (field == "names") names(current) <- structure(1:3, class = "labels")
        if (field == "dim") dim(current) <- c(1+1i, 3+0i)
        if (field == "attr") attr(current, "dim") <- c(1+1i, 3+0i)
    }, warning = function(w) {
        late <<- background(echo, current)
        invokeRestart("muffleWarning")
    }), error = identity)
    stopifnot(inherits(problem, "error"),
              grepl("in-place", conditionMessage(problem), fixed = TRUE),
              is.null(late), is.null(attributes(current)))
}
stopifnot(cancel(block), identical(wait(background(echo, current)), c(1, 2, 3)))

# The compiled [[<- fast paths check the RHS for cycles before storing it.
# Looking at an ALTREP list element can re-enter R during that check.
block <- background(spin)
incoming <- threadpolicy::native_lazy_list(1L, function(i) {
    late <<- background(echo, target)
    i
})
for (rank in 1:3) {
    target <- list(7L)
    if (rank > 1L) dim(target) <- rep(1L, rank)
    late <- NULL
    replace <- compiler::cmpfun(switch(rank,
        function() target[[1L]] <<- incoming,
        function() target[[1L, 1L]] <<- incoming,
        function() target[[1L, 1L, 1L]] <<- incoming))
    problem <- tryCatch(replace(), error = identity)
    stopifnot(inherits(problem, "error"),
              grepl("in-place", conditionMessage(problem), fixed = TRUE),
              is.null(late), identical(target[[1L]], 7L))
}
stopifnot(cancel(block), identical(wait(background(echo, target)), target))

# A length method can lend the seed after the RNG has decided to reuse
# it. Reseeding only needs the kind of the previous generator. Drawing
# from the stream also reads its length and must preserve the lent seed.
options(threads.rng = "explicit")
old <- compiler::enableJIT(0)
capture_seed <- function() {
    if (is.null(saved)) saved <<- background(echo, .Random.seed)
}
set.seed(8L)
new_seed <- .Random.seed
set.seed(7L)
old_seed <- .Random.seed
draw <- runif(1L)
next_seed <- .Random.seed
kind <- old_seed[1L]
compact <- kind:(kind + length(old_seed) - 1L)
.Random.seed <- compact
stopifnot(!threadpolicy::native_materialized(compact))
set.seed(8L)
stopifnot(identical(.Random.seed, new_seed), !threadpolicy::native_materialized(compact))
for (fn in list(capture_seed, compiler::cmpfun(capture_seed))) {
    block <- background(spin)
    saved <- NULL
    .Random.seed <- threadpolicy::native_integer_view(old_seed, fn)
    set.seed(8L)
    stopifnot(is.null(saved), identical(.Random.seed, new_seed))
    .Random.seed <- threadpolicy::native_integer_view(old_seed, fn)
    stopifnot(identical(runif(1L), draw), thread_status(saved) == "queued",
              cancel(block), identical(wait(saved), old_seed),
              identical(.Random.seed, next_seed))
}

# A length method can also remove the binding. The seed must remain
# live until the RNG has copied its contents, then become collectible.
release <- function(e) released <<- TRUE
drop_seed <- function() {
    rm(.Random.seed, envir = globalenv())
    invisible(gc())
    stopifnot(!released)
}
for (fn in list(drop_seed, compiler::cmpfun(drop_seed))) {
    released <- FALSE
    .Random.seed <- local({
        x <- threadpolicy::native_integer_view(old_seed, fn)
        token <- new.env(parent = emptyenv())
        reg.finalizer(token, release)
        attr(x, "token") <- token
        x
    })
    stopifnot(identical(runif(1L), draw), identical(.Random.seed, next_seed))
    invisible(gc())
    stopifnot(released)
}

# Reading the next ALTREP element can lend the previous loop value.
# Reuse is safe only if the value is still unique after the callback.
iterate <- function(make, x) {
    job <- NULL
    values <- make(2L, function(i) {
        if (i == 2L) job <<- background(echo, item)
        x[[i]]
    })
    for (item in values) {}
    stopifnot(identical(item, x[[2L]]), thread_status(job) == "queued")
    job
}
for (fn in list(iterate, compiler::cmpfun(iterate))) {
    block <- background(spin)
    strings <- fn(threadpolicy::native_lazy_strings, c("first", "second"))
    bytes <- fn(threadpolicy::native_lazy_raw, as.raw(1:2))
    stopifnot(cancel(block), identical(wait(strings), "first"),
              identical(wait(bytes), as.raw(1L)))
}

# A [[ method receives the current subscript. The next iteration
# must leave that value alone after the method passes it to a worker.
indexed <- structure(list(4L, 5L, 6L), class = "indexed")
extract <- function(x, i, ...) {
    if (i == 1L) job <<- background(echo, i)
    unclass(x)[[i]]
}
for (fn in list(extract, compiler::cmpfun(extract))) {
    `[[.indexed` <- fn
    block <- background(spin)
    stopifnot(identical(lapply(indexed, identity), unclass(indexed)))
    single <- job
    stopifnot(identical(vapply(indexed, identity, 0L), 4:6))
    typed <- job
    stopifnot(identical(mapply(`+`, 1L, indexed), 5:7))
    multiple <- job
    stopifnot(cancel(block), identical(wait(single), 1L),
              identical(wait(typed), 1L), identical(wait(multiple), 1L))
}

# An eapply callback can read the subscript of its argument expression
# and return it or pass it to a worker before the next iteration.
bindings <- list2env(list(a = 4L, b = 5L, c = 6L))
index <- function(x) {
    i <- eval(substitute(x)[[3L]], parent.frame())
    if (i == 1L) saved <<- background(echo, i)
    i
}
for (fn in list(index, compiler::cmpfun(index))) {
    block <- background(spin)
    indices <- eapply(bindings, fn, USE.NAMES = FALSE)
    stopifnot(thread_status(saved) == "queued", cancel(block),
              identical(wait(saved), 1L), identical(indices, as.list(1:3)))
}

# mapply puts the subscript in the call. A callback can also pass
# the entire argument expression or call to a worker.
capture <- function(x) {
    if (x == 1L) {
        expected <<- deparse(substitute(x))
        argument <<- background(echo, substitute(x))
        invocation <<- background(echo, sys.call())
    }
    x
}
block <- background(spin)
stopifnot(identical(mapply(capture, 1:3), 1:3), cancel(block),
          identical(deparse(wait(argument)), expected),
          identical(deparse(wait(invocation)[[2L]]), expected))
invisible(compiler::enableJIT(old))

# An active binding writes through a function, outside the vector store.
e <- new.env()
makeActiveBinding("item", function(value) job <<- background(echo, value), e)
e$item <- 11L
stopifnot(identical(wait(job), 11L))

options(threads = 2L)

# A non-local replacement copies the modified path. An error in the
# index prevents the final assignment and leaves the binding alone.
shared <- list(17L)
replace <- function() shared[[absent]] <<- 42L
message <- tryCatch(wait(background(replace)), thread_error = conditionMessage)
stopifnot(grepl("absent", message, fixed = TRUE),
          identical(shared, list(17L)))
replace <- function() shared[[1L]] <<- 42L
old <- shared
stopifnot(identical(wait(background(replace)), 42L),
          identical(shared, list(42L)), identical(old, list(17L)))
shared <- old

# A privately owned binding can refer to a shared list. Only the modified
# path needs copying. Reading and updating its nested fields are ordinary R.
edit <- function(x) {
    change <- function() x[[1L]][[1L]] <<- 42L
    change()
    x
}
value <- list(shared, shared)
jobs <- list(background(edit, value), background(edit, value))
for (f in jobs)
    stopifnot(identical(wait(f), list(list(42L), shared)))
stopifnot(identical(value, list(list(17L), list(17L))))
cat("Non-local replacement checks binding ownership before assignment passed\n")
