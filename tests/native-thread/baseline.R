# Run with the same flags and workload in pristine and modified R.
options(warn = 2)
args <- commandArgs(trailingOnly = TRUE)
profile <- identical(args[1L], "--callgrind")
if (!profile && length(args)) local({
  width <- as.integer(args)
  stopifnot(length(width) == 1L, width %in% 1:8)
  options(threads = width)
  released <- FALSE
  hold <- function() {
    while (!released) {}
    TRUE
  }
  jobs <- lapply(seq_len(width), function(i) background(hold))
  while (any(vapply(jobs, thread_status, "") == "queued")) {}
  released <- TRUE
  stopifnot(all(vapply(jobs, wait, FALSE)),
            length(unique(vapply(jobs, function(f) thread_info(f)[["worker"]], 0))) == width,
            thread_info()$workers == width,
            thread_info()$pending == 0L)
})
stopifnot(identical(1L + 1L, 2L))
stopifnot(identical(lapply(1:5, function(x) x * 2L), as.list((1:5) * 2L)))
local({
  make <- function() { x <- 0L; function() { x <<- x + 1L; x } }
  f <- make()
  stopifnot(f() == 1L, f() == 2L)
  env <- new.env(parent = baseenv()); env$x <- 7L
  delayedAssign("y", x + 1L, assign.env = env, eval.env = env)
  stopifnot(env$y == 8L)
  x <- seq_len(100000); y <- x; y[[2L]] <- 42L
  stopifnot(x[[2L]] == 2L, y[[2L]] == 42L)
  for (i in seq_len(20L)) {
    xs <- lapply(seq_len(1000L), function(j) list(i, j, rep.int(j, 30L)))
    gc()
    stopifnot(xs[[1000L]][[2L]] == 1000L)
  }
  got <- tryCatch(stop("expected test condition"), error = conditionMessage)
  stopifnot(identical(got, "expected test condition"))
})

cases <- list(
  arithmetic_loop = function() {
    s <- 0
    for (i in seq_len(3000000L)) s <- s + (i %% 97L)
    s
  },
  closures = function() {
    f <- function(x) { x <- as.double(x); x * x + 1 }
    sum(vapply(seq_len(500000L), f, numeric(1)))
  },
  allocations = function() {
    sum(vapply(seq_len(200000L), function(i) sum(rep.int(as.double(i), 64L)), numeric(1)))
  },
  vector_arithmetic = function() {
    x <- seq_len(5000000L) / 1000
    sum(sin(x) * cos(x) + sqrt(x))
  },
  environment_lookup = function() {
    e <- new.env(parent = emptyenv()); e$x <- 1
    s <- 0
    for (i in seq_len(5000000L)) s <- s + e$x
    s
  }
)
# Use the same inputs in the profiler. Only count the warmed call.
if (profile) {
  stopifnot(length(args) == 2L, args[[2L]] %in% names(cases))
  dyn.load(paste0("region", .Platform$dynlib.ext))
  work <- cases[[args[[2L]]]]
  expected <- work()
  stopifnot(identical(work(), expected))
  invisible(gc())
  invisible(gc())
  invisible(.C("measure_start"))
  value <- work()
  invisible(.C("measure_end"))
  stopifnot(identical(value, expected))
  print(value)
  quit(save = "no")
}

# Warm each workload once, then collect raw timings rather than only a summary.
records <- list()
for (nm in names(cases)) {
  expected <- cases[[nm]]()
  for (iteration in seq_len(7L)) {
    gc()
    elapsed <- system.time(value <- cases[[nm]]())
    stopifnot(identical(value, expected))
    records[[length(records) + 1L]] <- data.frame(
      workload = nm, iteration = iteration, user = elapsed[["user.self"]],
      system = elapsed[["sys.self"]], elapsed = elapsed[["elapsed"]],
      result = value
    )
  }
}
result <- do.call(rbind, records)
write.csv(result, stdout(), row.names = FALSE)
cat("\n# Session\n")
print(sessionInfo())
if (length(args)) {
  stopifnot(thread_info()$pending == 0L, thread_info()$workers == as.integer(args))
  print(thread_info())
}
cat("\n# GC\n")
print(gc())
