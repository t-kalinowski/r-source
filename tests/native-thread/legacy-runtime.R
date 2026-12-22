options(threads = 3L, warn = 2)

# A call can first need the session heap well into a compiled expression.
# Neither the earlier R work nor arguments may be evaluated again.
state <- new.env(parent = emptyenv())
state$n <- 0L
work <- function(i) {
    state$n <- state$n + 1L
    e <- new.env(parent = emptyenv())
    parent.env(e) <- baseenv()
    x <- charToRaw(paste0("input ", i))
    list(identical(parent.env(e), baseenv()), x, rawToChar(x), trunc(i + .9),
         range(c(i, 7L)), topenv(e), bitwXor(i, 123L), as.Date("2026-12-22"))
}
for (fn in list(work, compiler::cmpfun(work))) {
    ref <- work(4L)
    state$n <- 0L
    job <- background(fn, 4L)
    stopifnot(identical(wait(job), ref), state$n == 1L,
              thread_info(job)[["exclusive"]] == 1)
}

# Connections and the file table need one owner through on.exit().
round_trip <- function(i) {
    path <- tempfile()
    on.exit(unlink(path))
    writeLines(paste("item", i), path)
    stream <- file(path, open = "r")
    on.exit(close(stream), add = TRUE, after = FALSE)
    list(file.exists(path), readLines(stream), Sys.getenv("HOME"), getwd())
}
before <- showConnections(all = TRUE)
stopifnot(identical(mtlapply(1:12, round_trip), lapply(1:12, round_trip)),
          identical(showConnections(all = TRUE), before))

setClass("ThreadValue", slots = c(x = "integer"))
invisible(setGeneric("threadValue", function(x) standardGeneric("threadValue")))
setMethod("threadValue", "ThreadValue", function(x) x@x)
input <- new("ThreadValue", x = 1L)
use_slots <- function(i) {
    y <- input
    y@x <- i
    list(threadValue(y), input@x, inherits(input, "ThreadValue"))
}
stopifnot(identical(mtlapply(1:8, use_slots), lapply(1:8, use_slots)),
          identical(input@x, 1L))
setMethod("cbind2", c("ThreadValue", "ThreadValue"),
          function(x, y) cbind(x@x, y@x))
setMethod("rbind2", c("ThreadValue", "ThreadValue"),
          function(x, y) rbind(x@x, y@x))
combine <- function(x) list(cbind(x, x), rbind(x, x))
stopifnot(identical(wait(background(combine, input)), combine(input)))

draw <- function() {
    pdf(NULL)
    on.exit(dev.off())
    grid::grid.newpage()
    grid::grid.rect()
    plot.new()
    plot.window(c(0, 1), c(0, 1))
    par("usr")
}
device <- dev.cur()
stopifnot(identical(wait(background(draw())), draw()), identical(dev.cur(), device))
cat("Session heap handoff, files, S4 methods and slots passed\n")
