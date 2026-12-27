# One fresh process per width. Width zero measures this build's lapply().
args <- commandArgs(TRUE)
stopifnot(length(args) >= 2L, as.integer(args[1L]) %in% 0:8,
          args[2L] %in% c("quick", "full"))
width <- as.integer(args[1L])
quick <- args[2L] == "quick"
cases <- args[-(1:2)]
options(threads = max(1L, width), warn = 2L)
invisible(compiler::enableJIT(0L))
invisible(gc.time(TRUE))
map <- if (width) mtlapply else lapply
info <- if (width) thread_info else function() NULL
records <- list()
timer_us <- median(replicate(101L, {
    start <- Sys.time()
    finish <- Sys.time()
    1e6 * (as.double(finish) - as.double(start))
}))

peak_rss <- 0
memory <- function() {
    status <- readLines("/proc/self/status")
    kib <- function(key) {
        field <- status[startsWith(status, paste0(key, ":"))]
        as.double(strsplit(field, "[[:space:]]+")[[1L]][2L])
    }
    # A later VmHWM reading can be lower after releasing a large vector.
    peak_rss <<- max(peak_rss, kib("VmHWM"))
    c(rss = kib("VmRSS"), peak = peak_rss)
}

# Read the cumulative collection number only at the ends of a continuous
# sample. No logging, forced collection or timing inside its map loop.
collect <- function() {
    lines <- capture.output({
        start <- Sys.time()
        invisible(gc(verbose = TRUE))
        finish <- Sys.time()
        ms <- 1000 * (as.double(finish) - as.double(start))
    }, type = "message")
    count <- as.integer(strsplit(lines[1L], " ")[[1L]][3L])
    list(count = count, ms = ms, rss = memory()[["rss"]])
}

measure <- function(name, x, fun, calls, retained = calls, operation = map,
                    submissions = 1L, bindings = FALSE) {
    if (length(cases) && !name %in% cases) return(invisible(NULL))
    expected <- lapply(x, fun)
    force(operation)
    sample <- function(phase, i, n = 1L) {
        continuous <- phase %in% c("keep", "drop")
        keep <- phase == "keep"
        warm <- phase %in% c("warm", "idle", "burst")
        set.seed(47L)
        if (width) invisible(runif(6L * submissions * (n + warm)))
        target <- .Random.seed
        set.seed(47L)
        if (keep) results <- vector("list", n)
        if (continuous) initial <- collect()
        idle <- NA_real_
        if (warm) invisible(operation(x, fun))
        if (bindings) for (e in x) e$value <- NULL
        if (phase == "idle") {
            cpu <- proc.time()
            Sys.sleep(0.1)
            idle <- 1000 * sum((proc.time() - cpu)[1:2])
        }
        before <- info()
        gc_start <- gc.time()
        cpu <- proc.time()
        if (n == 1L) {
            start <- Sys.time()
            answer <- operation(x, fun)
        } else if (keep) {
            start <- Sys.time()
            for (j in seq_len(n)) results[[j]] <- operation(x, fun)
        } else {
            start <- Sys.time()
            for (j in seq_len(n)) answer <- operation(x, fun)
        }
        finish <- Sys.time()
        cpu <- proc.time() - cpu
        gc_ms <- 1000 * (gc.time() - gc_start)[3L]
        after <- info()
        elapsed <- as.double(finish) - as.double(start)
        status <- memory()
        stopifnot(identical(.Random.seed, target))
        if (keep) stopifnot(all(vapply(results, identical, FALSE, expected)))
        else stopifnot(identical(answer, expected))
        if (bindings) stopifnot(identical(lapply(x, function(e) e$value), expected))
        answer <- results <- NULL
        collections <- reclaim <- retained <- NA_real_
        if (continuous) {
            final <- collect()
            collections <- final$count - initial$count - 1L
            reclaim <- final$ms
            retained <- final$rss
        }
        # Revisions expose different sets of runtime counters.
        delta <- function(key) {
            if (is.null(before[[key]])) NA_real_ else after[[key]] - before[[key]]
        }
        records[[length(records) + 1L]] <<- data.frame(
            workload = name, phase, width, sample = i, calls = n, inputs = length(x),
            elapsed_ms = 1000 * elapsed, us_per_call = 1e6 * elapsed / n, timer_us,
            cpu_ms = 1000 * sum(cpu[1:2]), idle_cpu_ms = idle,
            rss_kib = status[["rss"]], peak_kib = status[["peak"]],
            retained_kib = retained, reclaim_ms = reclaim, auto_gc = collections, gc_ms,
            requests = delta("requests"), session_requests = delta("session_requests"),
            worker_pages = delta("worker_pages"), worker_gc = delta("worker_collections"),
            park_ms = 1000 * delta("park_seconds"), gc_wait_ms = 1000 * delta("gc_wait_seconds"),
            gc_pause_ms = 1000 * delta("gc_pause_seconds"))
    }
    if (!length(records) && name %in% c("identity", "future")) sample("first", 1L)
    small <- name %in% c("identity", "increment", "future")
    if (small) for (i in seq_len(if (quick) 1L else 5L)) sample("idle", i)
    reps <- if (small) 21L else if (quick) 3L else 7L
    for (i in seq_len(reps)) sample("warm", i)
    if (small) for (i in seq_len(7L)) sample("burst", i, 40L)
    n <- if (quick) max(2L, calls %/% 32L) else calls
    sample("drop", 1L, n)
    sample("keep", 1L, if (quick) n else retained)
}

measure("identity", 1:2, identity, 50000L)
measure("increment", 1:200, compiler::cmpfun(function(i) i + 1L), 2000L)
compute <- compiler::cmpfun(function(n) {
    total <- 0
    for (j in seq_len(n)) total <- total + 1.25
    total
})
measure("balanced", rep(32768L, 40L), compute, 12L)
measure("uneven", rep(c(131072L, 8192L), c(8L, 32L)), compute, 12L)
native <- compiler::cmpfun(function(i) sum(sin(seq_len(262144L) + i)))
measure("native", 1:40, native, 12L)
many <- compiler::cmpfun(function(i) list(i, list(-i, i + 1L)))
# A named compact range uses ALTREP wrappers. Measure that path separately
# from the cost of returning distinct objects from ordinary integer inputs.
# e898f6b99e exhausts its cons cells when it retains all 100 batches.
measure("distinct", setNames(1:2000 + 0L, paste0("x", 1:2000)), many, 100L, retained = 25L)
measure("named", setNames(1:200, paste0("x", 1:200)), many, 20L)
measure("vector", 1L, compiler::cmpfun(function(i) rep.int(i + 0.5, 1048576L)), 12L)
temporary <- compiler::cmpfun(function(n) {
    x <- NULL
    for (j in seq_len(n)) x <- list(j, x)
    x[[1L]]
})
measure("temporary", rep(8192L, 20L), temporary, 12L)

# Opt in with --cases. The serial references apply the same callback
# directly, without creating futures. Each submitted future reserves its
# own stream. The two write workloads use the ordinary map operation.
if ("future" %in% cases) {
    roundtrip <- function(x, fun) list(wait(background(fun, x[[1L]])))
    measure("future", 1L, identity, 10000L,
            operation = if (width) roundtrip else lapply)
}
if ("batch" %in% cases) {
    batch <- function(x, fun) {
        jobs <- lapply(x, function(i) background(fun, i))
        lapply(jobs, wait)
    }
    x <- 1:128
    measure("batch", x, identity, 100L,
            operation = if (width) batch else lapply, submissions = length(x))
}
if (any(c("write_scalar", "write_list") %in% cases)) {
    slots <- lapply(1:8, function(i) new.env(parent = emptyenv()))
    scalar <- compiler::cmpfun(function(e) {
        for (i in seq_len(512L)) e$value <- i
        e$value
    })
    lists <- compiler::cmpfun(function(e) {
        for (i in seq_len(512L)) e$value <- list(i, i + 1L)
        e$value
    })
    measure("write_scalar", slots, scalar, 12L, bindings = TRUE)
    measure("write_list", slots, lists, 12L, bindings = TRUE)
}
if ("interpreted" %in% cases) {
    measure("interpreted", rep.int(4096L, 4L), function(n) {
        total <- 0
        for (j in seq_len(n)) total <- total + (j %% 97L)
        total
    }, 24L)
}
data <- do.call(rbind, records)
stopifnot(length(records) > 0L, all(cases %in% data$workload))
write.csv(data, row.names = FALSE)

dll <- normalizePath(Sys.getenv("EXPECTED_LIBR"), mustWork = TRUE)
stopifnot(any(endsWith(readLines("/proc/self/maps"), dll)))
cat("Loaded", dll, "\n")
