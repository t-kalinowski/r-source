# Keep the same API and the same 200 inputs per map. Compare an isolated
# warm call after a GC with consecutive calls that let R choose when to GC.
options(warn = 2L)
minutes <- faithful$waiting
resample <- function(i) {
    set.seed(i)
    draw <- sample(minutes, replace = TRUE)
    mean(draw)
}
expected <- lapply(1:200, resample)
run <- function(w, n, i) {
    map <- if (w == 0L) lapply else mtlapply
    invisible(gc())
    before <- thread_info()
    start <- as.numeric(Sys.time())
    for (j in seq_len(n)) actual <- map(1:200, resample)
    elapsed <- as.numeric(Sys.time()) - start
    after <- thread_info()
    stopifnot(identical(actual, expected))
    data.frame(w, n, i, ms = 1000*elapsed/n,
        requests = after$requests - before$requests,
        session = after$session_requests - before$session_requests,
        gc_ms = (after$gc_pause_seconds - before$gc_pause_seconds)*1000)
}
results <- list()
for (block in 1:3) {
    for (w in if (block == 2L) 5:0 else 0:5) {
        options(threads = max(w, 1L))
        run(w, 1L, 0L)
        for (i in 1:5)
            for (n in if (i %% 2L) c(1L, 20L) else c(20L, 1L))
                results[[length(results)+1L]] <- cbind(block,run(w,n,i))
    }
}
d <- do.call(rbind,results)
write.csv(d, "continuous.csv",row.names=FALSE)
m <- aggregate(cbind(ms,session,gc_ms) ~ n + w,d,median)
reference <- with(subset(m, w == 0L), setNames(ms, n))
m$speedup <- reference[as.character(m$n)] / m$ms
print(m)
