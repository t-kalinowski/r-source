# Render recorded times and package results without running the experiments.
version <- commandArgs(trailingOnly = TRUE)
results <- read.csv("tests/native-thread/compatibility/results.csv",
                    colClasses = "character", na.strings = character())
source("tests/native-thread/compatibility/probes.R")
stopifnot(length(version) == 1L, identical(results$package, names(probes)),
          all(results$serial == "match"), all(results$postjoin == "match"))

escape <- function(x) {
    x <- gsub("&", "&amp;", x, fixed = TRUE)
    x <- gsub("<", "&lt;", x, fixed = TRUE)
    gsub('"', "&quot;", x, fixed = TRUE)
}

calls <- vapply(probes, deparse1, "", collapse = "\n", width.cutoff = 64L)
options <- with(results, sprintf(
    '<option value="%s" data-call="%s" data-active="%s" data-error="%s">%s %s</option>',
    package, escape(calls), active, escape(worker_message), package, version))
page <- readLines("doc/native-threads-site/index.html")
page <- gsub("@VERSION@", version, page, fixed = TRUE)
page[page == "@PACKAGES@"] <- paste(options[order(tolower(results$package))], collapse = "\n")

# The examples compare with lapply in the same image.
evidence <- "tests/native-thread/evidence"
examples <- file.path(evidence, "examples")
page <- gsub("@EXAMPLES@", examples, page, fixed = TRUE)
files <- file.path(examples, sprintf("run%d.csv", 1:3))
samples <- do.call(rbind, lapply(files, read.csv))
times <- aggregate(samples[-(1:2)], samples["threads"], median)
widths <- 0:5
stopifnot(identical(times$threads, widths), all(table(samples$threads) == 15L))
times$pi_futures[1L] <- times$pi_map[1L]

timings <- function(label, ms, digits = 1L) {
    speedup <- round(ms[1L] / ms, 2)
    buttons <- sprintf('<button aria-label="Use %d %s">%d</button>',
                       widths, ifelse(widths == 1L, "thread", "threads"), widths)
    buttons[1L] <- "lapply"
    rows <- sprintf(paste0(
        '<tr><th scope="row">%s</th>',
        '<td><span class="elapsed"><i style="--length:%.2f%%"></i>%.*f ms</span></td>',
        '<td class="%s">%.2f×</td></tr>'),
        buttons, 100 * ms / max(ms), digits, ms, ifelse(speedup < 1, "slower", ""), speedup)
    paste(c(sprintf('<table class="timings" aria-label="%s">', label),
            '<thead><tr><th>Threads</th><th>Elapsed</th><th>Speedup</th></tr></thead>',
            '<tbody>', rows, '</tbody></table>'), collapse = "\n")
}
page[page == "@PI_MAP@"] <- timings("Estimate π with mtlapply", times$pi_map)
page[page == "@PI_FUTURES@"] <- timings("Estimate π with 60 futures", times$pi_futures)
files <- file.path(examples, sprintf("scaling%d.csv", 1:3))
scaling <- do.call(rbind, lapply(files, read.csv))
larger <- subset(scaling, n == 200L & size > 272L)
stopifnot(all(with(larger, table(workers, size)) == 15L))
panels <- vapply(c(272L, 1088L, 4352L, 17408L), function(n) {
    ms <- times$bootstrap
    if (n > 272L) {
        group <- aggregate(ms ~ workers, larger[larger$size == n, ], median)
        stopifnot(identical(group$workers, widths))
        ms <- group$ms
    }
    sprintf('<div data-size="%d"%s>%s</div>', n, if (n == 272L) "" else " hidden",
            timings("Bootstrap 200 means", ms, 2L))
}, "")
page[page == "@BOOTSTRAP@"] <- paste(panels, collapse = "\n")

files <- file.path(examples, sprintf("stock%d.csv", 1:3))
stock <- do.call(rbind, lapply(files, read.csv))
stopifnot(nrow(stock) == 15L, all(stock$threads == 0L))
fields <- c("loops", "lexical", "uneven", "tiny")
ms <- rbind(vapply(stock[fields], median, 0), times[-1L, fields])
stock_rows <- with(ms, sprintf(paste0(
    '<tr><th scope="row">%s</th><td>%.1f</td><td>%.1f</td>',
    '<td>%.1f</td><td>%.1f</td></tr>'),
    c("Stock R", widths[-1L]), loops, lexical, uneven, tiny))
page[page == "@STOCK@"] <- paste(stock_rows, collapse = "\n")
writeLines(page)
