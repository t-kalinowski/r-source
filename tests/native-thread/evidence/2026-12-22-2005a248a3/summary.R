# Pair timings within a process order and compare the pooled medians.
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L)
setwd(args[[1L]])
read_samples <- function(file, blocks, cells) {
    x <- read.csv(file, colClasses = c(lane = "character"))
    stopifnot(nrow(x) == blocks * 2L * cells, !anyNA(x),
              all(x$mode %in% c("before", "after")),
              all(x$block %in% seq_len(blocks)))
    x$lane[x$lane == "0"] <- "serial"
    samples <- paste0("ms.", 1:5)
    stopifnot(all(x[samples] > 0))
    by_cell <- split(x, list(x$name, x$lane), drop = TRUE)
    stopifnot(length(by_cell) == cells)
    summarize <- function(d) {
        group <- function(mode) {
            runs <- d[d$mode == mode, ]
            stopifnot(identical(runs$block, seq_len(blocks)))
            as.matrix(runs[samples])
        }
        before <- group("before")
        after <- group("after")
        delta <- 100 * (apply(after, 1L, median) / apply(before, 1L, median) - 1)
        data.frame(name = d$name[1L], lane = d$lane[1L], runs = length(delta),
                   before_ms = round(median(before), 4L),
                   after_ms = round(median(after), 4L),
                   change_pct = round(100 * (median(after) / median(before) - 1), 2L),
                   pair_low_pct = round(min(delta), 2L),
                   pair_high_pct = round(max(delta), 2L),
                   slower_pairs = sum(delta > 0))
    }
    out <- do.call(rbind, lapply(by_cell, summarize))
    out[order(match(out$name, unique(x$name)),
              match(out$lane, c("serial", "caller", 1:5))), ]
}
before_after <- rbind(read_samples("examples.csv", 6L, 54L),
                      read_samples("split.csv", 4L, 30L))
write.csv(before_after, "summary.csv", row.names = FALSE, quote = FALSE)
