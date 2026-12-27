# Run in a fresh Linux process at width two. Each argument gives a
# number of parked inputs. For example, use 1 16 128 1024.
sizes <- as.integer(commandArgs(trailingOnly = TRUE))
stopifnot(length(sizes) > 0L, all(sizes > 0L))
options(threads = 2L, warn = 2L)
invisible(compiler::enableJIT(0L))
set.seed(741L)

clock <- function() as.numeric(Sys.time())
memory <- function() {
    status <- readLines("/proc/self/status")
    field <- function(name) {
        line <- status[startsWith(status, paste0(name, ":"))]
        as.numeric(strsplit(line, "[[:space:]]+")[[1L]][[2L]])
    }
    c(virtual = field("VmSize"), rss = field("VmRSS"), peak = field("VmHWM"))
}
work <- function(i) sum(sin(seq_len(30000L) + i))
hold <- function(gate) {
    gate$active <- TRUE
    while (is.null(gate$release)) {}
    TRUE
}

measure <- function(n) {
    gate <- new.env(parent = emptyenv())
    gate$count <- 0L
    producer <- background(hold, gate)
    on.exit(gate$release <- TRUE)
    while (is.null(gate$active) && !resolved(producer)) thread_poll()
    stopifnot(!resolved(producer))
    last <- n + 1L
    idle <- memory()

    # Worker A runs the producer. On B, each input parks until the
    # last one requests this argument from the caller. Account for
    # the forced collection separately from resuming the parked calls.
    snapshot <- function() {
        stopifnot(gate$count == n, !resolved(producer))
        before <- thread_info()
        request <- clock()
        invisible(gc())
        finish <- clock()
        after <- thread_info()
        list(parked = memory(), at = request, gc = finish - request,
             stop = after$gc_wait_seconds - before$gc_wait_seconds,
             pause = after$gc_pause_seconds - before$gc_pause_seconds,
             resume = clock())
    }
    item <- function(i, report) {
        if (i == last) {
            force(report)
            gate$release <- TRUE
            return(report)
        }
        gate$count <- gate$count + 1L
        wait(producer)
        work(i)
    }
    start <- clock()
    answers <- mtlapply(seq_len(last), item, report = snapshot())
    finish <- clock()
    report <- answers[[last]]
    stopifnot(isTRUE(wait(producer)))

    # Run the same computation without waits, with both workers free.
    start_map <- clock()
    fresh <- mtlapply(seq_len(n), work)
    end_map <- clock()
    stopifnot(identical(answers[seq_len(n)], fresh),
              identical(fresh, lapply(seq_len(n), work)))
    invisible(gc())
    retained <- memory()
    data.frame(inputs = n, to_park_ms = 1e3 * (report$at - start),
               gc_ms = 1e3 * report$gc, stop_ms = 1e3 * report$stop,
               pause_ms = 1e3 * report$pause,
               pinned_ms = 1e3 * (finish - report$resume),
               fresh_ms = 1e3 * (end_map - start_map),
               idle_virtual_kib = idle[["virtual"]], idle_rss_kib = idle[["rss"]],
               parked_virtual_kib = report$parked[["virtual"]],
               parked_rss_kib = report$parked[["rss"]],
               peak_kib = retained[["peak"]], retained_kib = retained[["rss"]])
}
invisible(mtlapply(1:2, work))
write.csv(do.call(rbind, lapply(sizes, measure)), row.names = FALSE)
