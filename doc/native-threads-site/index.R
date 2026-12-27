# Prepare HTML fragments for the Quarto pages from the recorded experiments.
version <- commandArgs(trailingOnly = TRUE)
results <- read.csv("tests/native-thread/compatibility/results.csv",
                    colClasses = "character", na.strings = character())
source("tests/native-thread/compatibility/probes.R")
workers <- read.csv("tests/native-thread/evidence/runtime-redesign/package-workers.csv")
readCPU <- function(file) {
    x <- read.csv(file.path("tests/native-thread/compatibility", file))
    x <- subset(x, policy == "default" & width %in% c(2L, 5L) & package %in% results$package)
    x$observed <- x$overlap + x$host_handoffs_overlap
    stopifnot(all(x$matched_runs == 3L), all(x$different == 0L),
              all(x$observed + x$inconclusive == x$matched_runs))
    x
}
cpu <- readCPU("overlap.csv")
replay <- readCPU("overlap-repeat.csv")
two_cpu <- subset(cpu, width == 2L)
five_cpu <- subset(cpu, width == 5L)
single <- subset(workers, width == 1L)
pair <- subset(workers, width == 2L)
five <- subset(workers, width == 5L)
tested <- pair$status == "match"
stopifnot(length(version) == 1L, nrow(results) == 200L, all(results$stock == "ok"),
          identical(results$package, names(probes)),
          all(results[c("serial", "postjoin", "preload", "active", "worker")] == "match"),
          identical(results$package, single$package),
          identical(results$package, pair$package),
          identical(results$package, five$package),
          all(single$status == "match"), identical(pair$status, five$status),
          all(pair$status[!tested] == "excluded"), all(nzchar(pair$reason[!tested])),
          all(pair$matches[tested] == 2L), all(five$matches[tested] == 5L),
          nrow(two_cpu) == 16L, !anyDuplicated(two_cpu$package),
          identical(two_cpu$package, five_cpu$package),
          identical(cpu$package, replay$package), identical(cpu$width, replay$width),
          identical(cpu$checked, replay$checked))

escape <- function(x) {
    x <- gsub("&", "&amp;", x, fixed = TRUE)
    x <- gsub("<", "&lt;", x, fixed = TRUE)
    gsub('"', "&quot;", x, fixed = TRUE)
}

calls <- vapply(probes, deparse1, "", collapse = "\n", width.cutoff = 64L)
path <- with(single, ifelse(promoted == 1L,
    "The job took exclusive access through completion.",
    ifelse(exclusive == 0L, "The job needed no exclusive access.",
           sprintf("The job resumed after %d host call%s.", host_calls,
                   ifelse(host_calls == 1L, "", "s")))))
repeated <- ifelse(tested, "Matched at 2 and 5 workers.",
                   paste("Skipped.", pair$reason))
overlap <- setNames(character(nrow(results)), results$package)
overlap[two_cpu$package] <- paste0(
    ifelse(two_cpu$observed == 0L, "Inconclusive at two workers. Observed in ",
           sprintf("Observed in %d of 3 runs at two workers and ", two_cpu$observed)),
    sprintf("%d of 3%s at five.", five_cpu$observed,
            ifelse(two_cpu$observed == 0L, " runs", "")))
for (i in which(replay$observed != cpu$observed)) {
    pkg <- replay$package[i]
    overlap[pkg] <- sprintf("%s Repeat measurements showed overlap in %d of 3 runs at %s workers.",
                            overlap[pkg], replay$observed[i], if (replay$width[i] == 5L) "five" else "two")
}
options <- with(results, sprintf(
    '<option value="%s" data-call="%s" data-path="%s" data-repeat="%s" data-cpu="%s">%s %s</option>',
    package, escape(calls), escape(path), escape(repeated), overlap, package, version))
sections <- c("models", "install", "maps", "futures", "packages", "performance")
files <- setNames(sections, sections)
ref <- paste0("native-threads-", version)
if (version == "dev") {
    ref <- "native-threads-r-4.6.2"
    version <- "0.0.0"
    files["install"] <- "build"
}
templates <- lapply(files, function(name)
    readLines(file.path("doc/native-threads-site", paste0(name, ".html"))))
page <- unlist(templates, use.names = FALSE)
page <- gsub("@REF@", ref, page, fixed = TRUE)
page <- gsub("@VERSION@", version, page, fixed = TRUE)

# Plot all four datasets on the same axes, using the fits from First steps.
model <- function(i) {
    x <- anscombe[[i]]
    y <- anscombe[[i + 4]]
    line <- coef(lm(y ~ x))
    points <- sprintf('<circle cx="%.2f" cy="%.2f" r="3.8"/>', 10 + 7 * x, 106 - 7 * y)
    ends <- 106 - 7 * (line[[1]] + c(2, 20) * line[[2]])
    paste0('<div class="fit"><svg viewBox="0 0 160 112" role="img" ',
           'aria-label="Anscombe dataset ', i, ' and its fitted line">',
           '<path d="M14 6V100H156" class="axis"/>',
           sprintf('<line x1="24" y1="%.2f" x2="150" y2="%.2f"/>', ends[1], ends[2]),
           paste(points, collapse = ""), '</svg><code>fit(', i, ')</code></div>')
}
page[page == "@MODELS@"] <- paste(vapply(1:4, model, ""), collapse = "\n")
page <- gsub("@REPEATED@", sum(tested), page, fixed = TRUE)
access <- with(subset(workers, status == "match"),
               rowsum(cbind(matches - exclusive, exclusive - promoted, promoted, matches), width))
stopifnot(identical(rownames(access), c("1", "2", "5")), all(access >= 0L))
labels <- c("No exclusive access", "Resumed after host calls", "Exclusive to the end", "Total jobs")
page[page == "@ACCESS@"] <- paste(vapply(seq_along(labels), function(i) {
    counts <- access[, i]
    cells <- sprintf('<td style="--share:%.1f%%">%d</td>', 100 * counts / access[, 4L], counts)
    sprintf('<tr><th scope="row">%s</th>%s</tr>', labels[i], paste(cells, collapse = ""))
}, ""), collapse = "\n")
page <- gsub("@TWO_CPU@", sum(two_cpu$observed), page, fixed = TRUE)
page <- gsub("@FIVE_CPU@", sum(five_cpu$observed), page, fixed = TRUE)
page <- gsub("@REPLAY_CPU@", sum(replay$observed), page, fixed = TRUE)
page <- gsub("@CPU_ANSWERS@", format(sum(cpu$checked), big.mark = ","), page, fixed = TRUE)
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
control <- subset(scaling, n == 200L & method == "worker")
stopifnot(all(table(control$size) == 15L))
scaling <- subset(scaling, method != "worker")
warm <- subset(scaling, n == 200L & size == 272L & workers == 5L)
reads <- unique(warm$requests)
stopifnot(nrow(warm) == 15L, length(reads) == 1L, all(warm$session_requests == 0L))
page <- gsub("@BOOT_READS@", format(reads, big.mark = ","), page, fixed = TRUE)
coordination <- read.csv(file.path(examples, "coordination.csv"))
work <- read.csv(file.path(examples, "instruction-current.csv"))
builds <- c("63aab4ed51", unique(work$revision))
variants <- c(classed = "Classed cache", plain = "Plain cache",
              generic = "mean()", direct = "mean.default()")
stopifnot(length(builds) == 2L, setequal(coordination$build, builds),
          all(with(coordination, table(case, build, workers)) == 15L))
drawTable <- function(field, label, display) {
    medians <- with(coordination, tapply(field, list(case, build, workers), median))
    groups <- vapply(widths[-1L], function(n) {
        values <- medians[names(variants), builds, as.character(n)]
        rows <- sprintf('<tr><th scope="row">%s</th><td>%s</td><td>%s</td></tr>',
                        variants, display(values[, 1L]), display(values[, 2L]))
        paste(c(sprintf('<tbody data-threads="%d" hidden>', n), rows, '</tbody>'),
              collapse = "\n")
    }, "")
    paste(c(sprintf('<table class="instructions" aria-label="%s">', label),
        '<thead><tr><th scope="col">12 draws</th><th scope="col">Before</th><th scope="col">After</th></tr></thead>',
        groups, '</table>'), collapse = "\n")
}
page[page == "@SESSION_REQUESTS@"] <- drawTable(coordination$session_requests,
    "Requests sent to the session", function(x) format(x, trim = TRUE, big.mark = ","))
page[page == "@DRAW_TIMES@"] <- drawTable(coordination$ms,
    "Elapsed time for 12 draws", function(x) sprintf("%.2f ms", x))
executions <- c("1", "worker", as.character(2:5))
stopifnot(setequal(work$mode, executions), all(table(work$mode) == 3L),
          length(unique(work$revision)) == 1L,
          all(work$total == rowSums(work[c("session", paste0("worker", 1:5))], na.rm = TRUE)))
counts <- vapply(executions, function(m) median(work$total[work$mode == m]), 0)
five_work <- subset(work, mode == "5" & total == counts["5"])[1L, ]
page <- gsub("@MEASURED_BUILD@", unique(work$revision), page, fixed = TRUE)
page <- gsub("@SESSION_INS@", sprintf("%.2f", five_work$session / 1e6), page, fixed = TRUE)
page <- gsub("@WORKER_INS@", sprintf("%.2f", (five_work$total - five_work$session) / 1e6),
             page, fixed = TRUE)
extra <- sprintf("%.2f%%", 100 * (counts / counts[1L] - 1))
extra[1L] <- "—"
rows <- sprintf('<tr><th scope="row">%s</th><td>%.2f M</td><td>%s</td></tr>',
                c("Session", "One worker", paste(2:5, "workers")), counts / 1e6, extra)
page[page == "@INSTRUCTIONS@"] <- paste(rows, collapse = "\n")
larger <- subset(scaling, n == 200L & size > 272L)
stopifnot(all(with(larger, table(workers, size)) == 15L))
sampleTimes <- function(n) {
    if (n == 272L) return(times$bootstrap)
    group <- aggregate(ms ~ workers, larger[larger$size == n, ], median)
    stopifnot(identical(group$workers, widths))
    group$ms
}
panels <- vapply(c(272L, 1088L, 4352L, 17408L), function(n) {
    ms <- sampleTimes(n)
    solo <- median(control$ms[control$size == n])
    sprintf('<div data-size="%d" data-worker="%.2f" data-ms="%s"%s>%s</div>',
            n, solo, paste(ms, collapse = ","), if (n == 272L) "" else " hidden",
            timings("Bootstrap 200 means", ms, 2L))
}, "")
page[page == "@BOOTSTRAP@"] <- paste(panels, collapse = "\n")

files <- file.path(examples, sprintf("stock%d.csv", 1:3))
stock <- do.call(rbind, lapply(files, read.csv))
stopifnot(nrow(stock) == 15L, all(stock$threads == 0L))
comparison <- function(field, digits) {
    stock_ms <- median(stock[[field]])
    fork_ms <- times[[field]][widths %in% c(0L, 5L)]
    c(sprintf("%.*f ms", digits, c(stock_ms, fork_ms)),
      sprintf("%.2f×", stock_ms / fork_ms[2L]))
}
page[page == "@STOCK_COMPARISON@"] <- paste(sprintf(
    '<tr><th scope="row">%s</th><td>%s</td><td>%s</td></tr>',
    c("Stock lapply", "Fork lapply", "5 workers", "vs stock"),
    comparison("pi_map", 1L), comparison("bootstrap", 2L)), collapse = "\n")

cores <- read.csv(file.path(examples, "cores.csv"))
per_core <- with(cores, tapply(ms, list(name, width), median))
slowdown <- 100 * (per_core[, "5"] / per_core[, "1"] - 1)
page <- gsub("@CORE_COST@", sprintf("%.1f–%.1f%%", min(slowdown), max(slowdown)),
             page, fixed = TRUE)
# The profile is a separate five-runner experiment on the same inputs.
phases <- read.csv(file.path(examples, "phases.csv"))
cases <- c(bootstrap = "200 resamples × 272 values", writes = "Same draws with shared writes",
           more = "2,000 resamples × 272 values",
           larger = "200 resamples × 17,408 values", pi = "Estimate π",
           argument = "Add an argument", lookup = "Look up a free variable",
           uneven = "Long calls first", tiny = "200 increments")
page[page == "@PHASE_OPTIONS@"] <- paste(sprintf('<option value="%s">%s</option>',
                                                names(cases), cases), collapse = "\n")
phaseTable <- function(work) {
    x <- subset(phases, name == work & threads == 5L)
    stopifnot(nrow(x) == 15L)
    # Use the same observation for all parts so they add up to the total.
    row <- x[order(x$total)[8L], ]
    labels <- c("Start", "Worker loop", "Spread", "Finish", "Total")
    ms <- unlist(row[c("start", "loop", "spread", "finish", "total")])
    pct <- 100 * ms / row$total
    cells <- sprintf(paste0('<tr><th scope="row">%s</th>',
        '<td><span class="elapsed"><i style="--length:%.2f%%"></i>%.3f ms</span></td>',
        '<td>%.1f%%</td></tr>'), labels, pct, ms, pct)
    detail <- sprintf(paste0("Workers sent %d session requests. Per worker, the loop included ",
                             "%.3f ms requesting and waiting for replies, %.3f ms waiting ",
                             "to read shared tables and %.3f ms collecting private objects."),
                      row$session_requests, row$session_ms, row$gate_ms, row$gc_ms)
    if (work == "writes")
        detail <- paste("Each draw saves its mean in an environment and updates a progress option.", detail)
    paste(c(sprintf('<tbody data-case="%s" data-detail="%s"%s>', work, detail,
                    if (work == "bootstrap") "" else " hidden"), cells, '</tbody>'),
          collapse = "\n")
}
page[page == "@PHASES@"] <- paste(vapply(names(cases), phaseTable, ""), collapse = "\n")
updates <- subset(read.csv(file.path(examples, "publish.csv")), width == 5L)
stopifnot(all(table(updates$when) == 15L))
elapsed <- with(updates, tapply(ms, when, median))
page <- gsub("@EACH_DRAW@", sprintf("%.2f", elapsed["each"]), page, fixed = TRUE)
page <- gsub("@AFTER_MAP@", sprintf("%.2f", elapsed["after"]), page, fixed = TRUE)
outside <- function(work) {
    x <- subset(phases, name == work & threads == 5L)
    stopifnot(nrow(x) == 15L)
    sprintf("%.1f%%", with(x, median(100 * (start + finish) / total)))
}
cost <- read.csv(file.path(examples, "cost.csv"))
jobs <- subset(cost, name == "pi" & mode == "futures")
maps <- subset(cost, name == "pi" & mode == "map")
stopifnot(nrow(jobs) == 15L, nrow(maps) == 15L, all(maps$session == 0L),
          median(jobs$session) == median(maps$session))
page <- gsub("@SMALL_OVERHEAD@", outside("bootstrap"), page, fixed = TRUE)
page <- gsub("@LARGE_OVERHEAD@", outside("larger"), page, fixed = TRUE)
page <- gsub("@FUTURE_VISITS@", median(jobs$session), page, fixed = TRUE)
loops <- subset(cost, name == "lookup" & mode %in% c("worker", "serial"))
stopifnot(all(table(loops$mode) == 15L))
elapsed <- with(loops, tapply(elapsed, mode, median))
page <- gsub("@LOOKUP_WORKER@", sprintf("%.1f", elapsed["worker"]), page, fixed = TRUE)
page <- gsub("@LOOKUP_SERIAL@", sprintf("%.1f", elapsed["serial"]), page, fixed = TRUE)

lookup <- read.csv(file.path(examples, "long-maps", "shared-lookup.csv"))
lookup <- subset(lookup, series == "order" & mode == "five")
lookup_times <- function(build) {
    rows <- lookup[lookup$build == build, ]
    stopifnot(nrow(rows) == 2L, setequal(rows$case, c("cold", "warm")), all(rows$n == 16L))
    rows$median_ms[match(c("cold", "warm"), rows$case)]
}
page[page == "@LOOKUPS@"] <- paste(sprintf(
    '<tr><th scope="row">%s</th><td>%.2f ms</td><td>%.2f ms</td></tr>',
    c("Worker", "Session"), lookup_times("bd8c3c0f12"), lookup_times("1564cc5917")), collapse = "\n")

fields <- c("loops", "lexical", "uneven", "tiny")
performance <- function(id, caption, labels, values, format) {
    rows <- sprintf(paste0('<tr><th scope="row">%s</th>',
                           paste(rep(paste0('<td>', format, '</td>'), 4), collapse = ""),
                           '</tr>'),
                    labels, values$loops, values$lexical, values$uneven, values$tiny)
    paste0('<table id="', id, '"', if (id == "speedup") " hidden" else "", '>',
           '<caption>', caption, '</caption>',
           '<thead><tr><th scope="col">Threads</th><th scope="col">Argument</th>',
           '<th scope="col">Lookup</th><th scope="col">Uneven</th>',
           '<th scope="col">Small maps</th></tr></thead>\n<tbody>\n',
           paste(rows, collapse = "\n"), '\n</tbody></table>')
}
ms <- rbind(vapply(stock[fields], median, 0), times[fields])
gain <- lapply(times[fields], function(x) x[1L] / x[-1L])
page[page == "@PERFORMANCE@"] <- paste(
    performance("elapsed", "Median elapsed time in milliseconds",
                c("Stock R", "lapply", widths[-1L]), ms, "%.1f"),
    performance("speedup", "Speedup over lapply in the fork", widths[-1L], gain, "%.2f×"),
    sep = "\n")
curves <- list(MAP = times$pi_map, JOBS = times$pi_futures,
               SMALL = times$bootstrap, LARGE = sampleTimes(17408L),
               LOOPS = times$loops, LEXICAL = times$lexical)
for (name in names(curves)) {
    elapsed <- curves[[name]]
    values <- paste(sprintf("%.2f×", elapsed[1L] / elapsed[-1L]), collapse = ",")
    page <- gsub(paste0("@", name, "@"), values, page, fixed = TRUE)
}

stopifnot(!any(grepl("@[A-Z_]+@", page)))
fragments <- split(page, rep(names(templates), lengths(templates)))
for (name in names(fragments)) {
    output <- file.path("doc/native-threads-guide/_generated", paste0(name, ".html"))
    writeLines(fragments[[name]], output)
}
