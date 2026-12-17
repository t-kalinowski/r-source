options(warn = 2, threads = 2L)

# Look up the registered method with only the generic in scope.
scope <- list2env(list(print = base::print), parent = emptyenv())
stopifnot(identical(getS3method("print", "thread_future", envir = scope),
                    base::print.thread_future))

cases <- list(
  arithmetic = function(x) x * x + 1L,
  control = function(x) {
    total <- 0L
    for (i in seq_len(x)) if (i %% 2L == 0L) total <- total + i else total <- total - i
    j <- x
    while (j > 0L) { total <- total + 1L; j <- j - 1L }
    total
  },
  defaults = function(x, y = x + 2L) x + y,
  lazy = function(x) {
    inner <- function(a, b = stop("unused promise was forced")) a + 1L
    inner(x)
  },
  lists = function(x) list(value = x, values = c(x, x + 1L), nested = list(x + 2L)),
  local_environment = function(x) {
    e <- new.env(parent = emptyenv())
    e$value <- x
    change <- function() { e$value <<- e$value + 1L }
    change()
    e$value
  }
)
for (nm in names(cases)) {
  reference <- lapply(seq_len(12L), cases[[nm]])
  answer <- mtlapply(seq_len(12L), cases[[nm]])
  stopifnot(identical(answer, reference))
  cat("case:", nm, "passed\n")
}

# A captured lexical environment is read-only to workers; its values are snapshots.
x <- 5L
f <- background(x + 1L)
x <- 99L
stopifnot(identical(wait(f), 6L), x == 99L)

# Compose without occupying a worker waiting on a predecessor.
f <- background(10L)
g <- then(f, function(x, offset) x + offset, offset = 7L)
h <- then(g, function(x) x * 2L)
stopifnot(identical(wait(h), 34L), identical(wait(g), 17L), identical(wait(f), 10L))

# Independent private allocations and collections overlap the main interpreter.
shared <- rep(2, 1000000L)
run <- function() background({
  values <- lapply(seq_len(5000L), function(i) rep.int(as.double(i), 64L))
  n <- 0
  for (i in seq_len(1000000L)) n <- n + (i %% 7L)
  gc()
  list(total = sum(shared), last = values[[5000L]])
})
futures <- lapply(seq_len(3L), function(i) run())
for (i in seq_len(10L)) {
  values <- lapply(seq_len(1000L), function(j) rep.int(j, 32L))
  gc()
  stopifnot(values[[1000L]][[1L]] == 1000L)
}
for (f in futures) {
  value <- wait(f)
  stopifnot(identical(value$total, 2000000), identical(value$last, rep.int(5000, 64L)))
}

f <- background(stop("intentional worker error"))
err <- tryCatch(wait(f), error = identity)
stopifnot(inherits(err, "error"), grepl("intentional worker error", conditionMessage(err), fixed = TRUE))
stopifnot(identical(wait(background(42L)), 42L))
cat("Core ordinary-R concurrency tests passed\n")
