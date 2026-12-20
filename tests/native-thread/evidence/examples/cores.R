# Linux x86-64 control using stock R on different physical cores.
# Each process runs the same amount of work. Exclude startup and transfers.
# Run on this host with taskset -c 0-5 Rscript --vanilla cores.R cores.csv.
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L)
library(parallel)
control <- function() {
    cl <- makePSOCKcluster(5L)
    on.exit(stopCluster(cl))
    pins <- clusterApply(cl, 1:5, function(cpu) {
        report <- system2("taskset", c("-pc", cpu, Sys.getpid()), stdout = TRUE)
        stopifnot(is.null(attr(report, "status")))
        assign("cpu", cpu, .GlobalEnv)
        cpu
    })
    stopifnot(identical(unlist(pins), 1:5))
    clusterEvalQ(cl, {
        weight <- 2.5
        sizes <- rep(52428L, 60L)
        add <- compiler::cmpfun(function(n, delta) {
            total <- 0
            for (i in seq_len(n)) total <- total + delta
            total
        })
        simulation <- compiler::cmpfun(function(i) {
            set.seed(i)
            x <- runif(50000)
            y <- runif(50000)
            4 * mean(x*x + y*y <= 1)
        })
        minutes <- faithful$waiting
        boot <- compiler::cmpfun(function(i) {
            set.seed(i)
            draw <- sample(minutes, replace = TRUE)
            mean(draw)
        })
        work <- list(argument = function() lapply(sizes, add, weight),
                     pi = function() lapply(1:60, simulation),
                     bootstrap = function() lapply(1:2000, boot))
        expected <- lapply(work, function(f) f())
        NULL
    })
    runs <- list()
    for (name in c("argument", "pi", "bootstrap")) {
        for (i in 0:11) {
            for (width in if (i %% 2L) c(1L, 5L) else c(5L, 1L)) {
                group <- cl[seq_len(width)]
                clusterCall(group, function() { invisible(gc()); NULL })
                result <- clusterCall(group, function(test) {
                    fn <- work[[test]]
                    start <- as.numeric(Sys.time())
                    value <- fn()
                    end <- as.numeric(Sys.time())
                    freq <- scan(sprintf("/sys/devices/system/cpu/cpu%d/cpufreq/scaling_cur_freq", cpu),
                                 quiet = TRUE)
                    stopifnot(identical(value, expected[[test]]))
                    data.frame(core = cpu, start, end, ms = (end - start) * 1000, mhz = freq / 1000)
                }, name)
                if (i) runs[[length(runs) + 1L]] <- data.frame(name, i, width, do.call(rbind, result))
            }
        }
    }
    do.call(rbind, runs)
}
d <- control()
write.csv(d, args[[1L]], row.names = FALSE)
print(aggregate(cbind(ms, mhz) ~ name + width, d, median))
print(aggregate(ms ~ name + width, aggregate(ms ~ name + width + i, d, max), median))
