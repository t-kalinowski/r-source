# Regenerate the compact samples and summary from the output of run.py.
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L)
setwd(args[[1L]])
raw <- read.csv("times.csv")
counts <- read.csv("counts.csv")
stopifnot(nrow(raw) == 8100L, nrow(counts) == 324L, all(raw$ms > 0),
          length(unique(c(raw$answers, counts$answers))) == 1L)
cat("SHA-256 of serialized reference answers", raw$answers[1L], "\n")

# Keep all individual times and the order in which processes ran.
dir.create("report", showWarnings = FALSE)
save_table <- function(x, path) {
    write.csv(x, file.path("report", path), row.names = FALSE, quote = FALSE)
}
samples <- reshape(subset(raw, select = -answers), direction = "wide",
                   idvar = c("block", "lane", "position", "mode", "name"),
                   timevar = "sample")
stopifnot(nrow(samples) == 1620L, !anyNA(samples))
save_table(samples, "samples.csv")
save_table(subset(counts, select = -c(block, position, answers)), "counts.csv")

# One ratio of pooled medians per comparison. Also keep the six paired
# differences between process medians, to show how stable the sign is.
lanes <- c("serial", "caller", as.character(1:5))
cases <- unique(raw$name)
summarize <- function(name, lane) {
    rows <- raw[raw$name == name & raw$lane == lane, ]
    cnt <- counts[counts$name == name & counts$lane == lane & counts$mode == "on", ]
    stopifnot(nrow(cnt) == 3L, nrow(rows) == 150L,
              all(table(rows$mode, rows$block) == 5L))
    ms <- tapply(rows$ms, rows$mode, median)
    by_process <- tapply(rows$ms, list(rows$mode, rows$block), median)
    change <- function(a, b) round(100 * (a/b - 1), 3)
    pairs <- change(by_process["on", ], by_process["off", ])
    data.frame(name, lane, original_ms = ms[["original"]], atomic_ms = ms[["atomic"]],
               auto_ms = ms[["auto"]], off_ms = ms[["off"]], on_ms = ms[["on"]],
               atomic_vs_original_pct = change(ms[["atomic"]], ms[["original"]]),
               auto_vs_original_pct = change(ms[["auto"]], ms[["original"]]),
               on_vs_off_pct = change(ms[["on"]], ms[["off"]]),
               paired_low_pct = min(pairs), paired_high_pct = max(pairs),
               slower_pairs = sum(pairs > 0),
               updates = with(cnt, median(main_inc + main_dec + worker_inc + worker_dec -
                                           main_retry - worker_retry)))
}
cells <- expand.grid(lane = lanes, name = cases, stringsAsFactors = FALSE)
cells <- subset(cells, name != "pi_futures" | !lane %in% c("serial", "caller"))
result <- do.call(rbind, Map(summarize, cells$name, cells$lane))
save_table(result, "summary.csv")
for (metric in c("atomic_vs_original_pct", "auto_vs_original_pct", "on_vs_off_pct")) {
    cat("\n", metric, "\n", sep = "")
    print(round(tapply(result[[metric]], list(factor(result$name, cases),
                                              factor(result$lane, lanes)), identity), 1))
}

# The supplementary study splits each serial workload into 60 calls.
extra <- read.csv("split.csv")
stopifnot(nrow(extra) == 480L, all(table(extra$name, extra$mode, extra$width) == 4L))
values <- as.vector(as.matrix(extra[paste0("ms.", 1:5)]))
medians <- tapply(values, lapply(extra[c("name", "width", "mode")], rep, times = 5L), median)
cat("\nSplit workloads, always atomic vs original (%)\n")
print(round(100 * (medians[, , "atomic"] / medians[, , "original"] - 1), 1))
cat("\nSplit workloads, on vs off (%)\n")
print(round(100 * (medians[, , "on"] / medians[, , "off"] - 1), 1))

# Repeat only the vector case in fresh processes with five workers.
vectors <- read.csv("vectors.csv")
stopifnot(nrow(vectors) == 32L, all(table(vectors$n, vectors$mode) == 4L))
times <- as.vector(as.matrix(vectors[paste0("ms.", 1:12)]))
ms <- tapply(times, lapply(vectors[c("n", "mode")], rep, times = 12L), median)
cat("\nFive-worker vector math in isolation (ms and % change)\n")
print(round(cbind(ms, atomic_pct = 100 * (ms[, "atomic"] / ms[, "original"] - 1),
                  on_pct = 100 * (ms[, "on"] / ms[, "off"] - 1)), 3))
