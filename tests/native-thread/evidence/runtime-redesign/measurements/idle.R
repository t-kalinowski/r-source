# Run one workload per process to isolate its resident high-water mark.
stopifnot(length(commandArgs(TRUE)) == 3L)
invisible(capture.output(source("tests/native-thread/map-benchmark.R")))
last <- data[data$phase == "keep", ]
stopifnot(nrow(last) == 1L)

# The map benchmark has dropped the retained answers and run a full GC.
# Measure the quiet interval independently of that reclamation.
pending <- if (width) thread_info()$pending else NA_real_
if (width) stopifnot(pending == 0)
cpu <- proc.time()
Sys.sleep(0.1)
idle <- 1000 * sum((proc.time() - cpu)[1:2])
status <- memory()
write.csv(data.frame(workload = last$workload, width, calls = last$calls,
                     pages = last$worker_pages, resident_kib = last$rss_kib,
                     reclaim_ms = last$reclaim_ms, post_gc_kib = last$retained_kib,
                     pending, idle_cpu_ms = idle, idle_kib = status[["rss"]],
                     peak_kib = status[["peak"]]), row.names = FALSE)
