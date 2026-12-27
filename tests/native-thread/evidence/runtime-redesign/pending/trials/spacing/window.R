args <- commandArgs(TRUE)
width <- as.integer(args[1L])
reps <- as.integer(args[2L])
dll <- normalizePath(Sys.getenv("EXPECTED_LIBR"), mustWork = TRUE)
stopifnot(width %in% c(2L, 5L), reps > 0L,
          any(endsWith(readLines("/proc/self/maps"), dll)))
options(threads = width, warn = 2L)
invisible(compiler::enableJIT(0L))
invisible(gc.time(TRUE))
dyn.load("probe.so")
info <- thread_info
operation <- mtlapply

# Preallocate the vectors so the gaps measure ordinary reductions.
v1 <- rep.int(0.5, 8192L)
v2 <- rep.int(0.5, 32768L)
v3 <- rep.int(0.5, 98304L)
v4 <- rep.int(0.5, 262144L)
gaps <- list(direct = NULL,
             timers = quote({gc_start <- gc.time(); cpu <- proc.time(); start <- Sys.time()}),
             benchmark = quote({before <- info(); gc_start <- gc.time()
                                cpu <- proc.time(); start <- Sys.time()}),
             sum1 = quote(sum(v1)), sum2 = quote(sum(v2)),
             sum3 = quote(sum(v3)), sum4 = quote(sum(v4)))

measure <- function(work, x, fun) {
    expected <- lapply(x, fun)
    op <- quote(operation(x, fun))
    stopifnot(identical(operation(x, fun), expected))
    set.seed(47L)
    invisible(runif(12L * reps * length(gaps)))
    target <- .Random.seed
    set.seed(47L)
    out <- vector("list", reps * length(gaps))
    Sys.sleep(0.005)
    k <- 0L
    for (i in seq_len(reps)) {
        order <- (seq_along(gaps) + i - 2L) %% length(gaps) + 1L
        for (j in order) {
            dt <- .Call("probe", op, gaps[[j]], expected, environment())
            k <- k + 1L
            out[[k]] <- c(i, j, dt)
        }
    }
    stopifnot(identical(.Random.seed, target), thread_info()$pending == 0L)
    a <- do.call(rbind, out)
    colnames(a) <- c("sample", "index", "gap_us", "map_us", "quiet_cpu_us",
                     "idle_cpu_us", "quiet_session_us", "idle_session_us",
                     "quiet_wall_us", "idle_wall_us", "total_cpu_us")
    data.frame(work, gap = names(gaps)[a[, "index"]], a[, -2L])
}

write.csv(rbind(measure("identity", 1:2, identity),
                measure("increment", 1:200, compiler::cmpfun(function(i) i + 1L))),
          row.names = FALSE)
