# Run from the source checkout on an idle six-core host. Each invocation
# gets a fresh R process and a single-threaded BLAS. Measure inside R.
args <- commandArgs(TRUE)
stopifnot(length(args) == 3L)
homes <- setNames(normalizePath(args[1:2], mustWork = TRUE), c("before", "after"))
out <- normalizePath(args[3L], mustWork = TRUE)
tests <- normalizePath("tests/native-thread", mustWork = TRUE)
study <- file.path(tests, "evidence/2026-12-22-atomic-refcount")
Sys.setenv(OPENBLAS_NUM_THREADS = 1, OMP_NUM_THREADS = 1, TZ = "UTC")
Sys.unsetenv(c("R_LIBS", "R_HOME", "STUDY_COUNTS"))
run <- function(mode, script, ...) {
    cmd <- c("-c", "0-5", file.path(homes[[mode]], "bin/Rscript"), "--vanilla",
             script, ...)
    lines <- system2("taskset", shQuote(cmd), stdout = TRUE)
    stopifnot(is.null(attr(lines, "status")))
    lines
}

# Take the two measurements of each cell in immediate succession.
# Reverse the order of builds and widths on alternate passes.
pair <- function(blocks, lanes, measure) {
    data <- list()
    for (block in seq_len(blocks)) {
        order <- function(x) if (block %% 2L) x else rev(x)
        for (lane in order(lanes)) {
            for (mode in order(names(homes))) {
                sample <- measure(mode, lane)
                data[[length(data) + 1L]] <- data.frame(block, mode, lane, sample)
                message(format(Sys.time(), "%T"), "  ", block, "  ", lane, "  ", mode)
            }
        }
    }
    do.call(rbind, data)
}

# The reference answer file has one serialization per workload, omitting
# the duplicate result for the futures version of the pi simulation.
answers <- file.path(out, "reference")
example <- function(mode, lane) {
    path <- tempfile()
    run(mode, file.path(study, "measure.R"), getwd(), lane, "5", path, homes[[mode]])
    actual <- paste0(path, ".answers")
    if (!file.exists(answers)) stopifnot(file.copy(actual, answers))
    contents <- function(path) readBin(path, "raw", file.size(path))
    stopifnot(identical(contents(actual), contents(answers)))
    times <- read.csv(path)
    stopifnot(nrow(times) == if (lane %in% c("serial", "caller")) 35L else 40L)
    times
}
split_case <- function(mode, lane) {
    times <- read.csv(text = run(mode, file.path(study, "split.R"), lane))
    stopifnot(nrow(times) == 25L)
    times
}
save_results <- function(times, file) {
    if ("result" %in% names(times))
        stopifnot(all(vapply(split(times$result, times$name),
                             function(x) all(x == x[1L]), logical(1))))
    wide <- reshape(times, direction = "wide", timevar = "sample", v.names = "ms",
                    idvar = c("block", "mode", "name", "lane"))
    stopifnot(!anyNA(wide))
    write.csv(wide, file.path(out, file), row.names = FALSE, quote = FALSE)
}

save_results(pair(6L, c("serial", "5", "1", "2", "3", "4", "caller"), example),
             "examples.csv")
save_results(pair(4L, 0:5, split_case), "split.csv")
