options(threads = 2L, warn = 2L)

# Keep one worker occupied while the other parks every map input.
# A lazy argument gives the caller a checkpoint after all inputs park.
gate <- new.env(parent = emptyenv())
gate$count <- 0L
producer <- background({
    gate$active <- TRUE
    while (is.null(gate$release)) {}
    TRUE
})
while (is.null(gate$active)) thread_poll()

n <- 128L
item <- function(i, start) {
    if (i == n + 1L) {
        force(start)
        return(i)
    }
    gate$count <- gate$count + 1L
    wait(producer)
    temporary <- numeric(262144L)
    temporary[[1L]] <- i
    sum(temporary)
}
answers <- mtlapply(seq_len(n + 1L), item, start = {
    stopifnot(gate$count == n, !resolved(producer))
    report <- gc(reset = TRUE)
    gate$trigger <- report["Vcells", "gc trigger"]
    gate$collections <- thread_info()$joint_collections
    gate$release <- TRUE
    TRUE
})
collections <- thread_info()$joint_collections
peak <- gc()["Vcells", "max used"]
stopifnot(identical(answers[seq_len(n)], as.list(as.double(seq_len(n)))),
          identical(answers[[n + 1L]], n + 1L), identical(wait(producer), TRUE),
          peak < 3 * gate$trigger,
          collections > gate$collections)
cat("Completed private allocations request collection before the map ends\n")

# Shared writes publish each vector before the invocation finishes.
# Overwritten vectors must not wait for a completed allocation prefix.
options(threads = 1L)
target <- new.env(parent = emptyenv())
initial <- gc(reset = TRUE)
before <- thread_info()$joint_collections
writer <- background({
    for (i in seq_len(n)) {
        value <- numeric(262144L)
        value[[1L]] <- i
        target$value <- value
    }
    target$done <- TRUE
    while (is.null(target$release)) {}
    TRUE
})
while (is.null(target$done)) thread_poll()
collections <- thread_info()$joint_collections
report <- gc()
target$release <- TRUE
stopifnot(identical(wait(writer), TRUE), identical(target$value[[1L]], as.double(n)),
          report["Vcells", "max used"] < 3 * initial["Vcells", "gc trigger"],
          collections > before)
cat("Shared overwrites request collection before the writer finishes\n")

# Age 16 MiB into the oldest generation. A young collection can free
# 2 MiB, but the worker result fits only after reclaiming the older vector.
options(threads = 2L)
cells_per_mb <- 1048576 / 8
for (map in c(TRUE, FALSE)) {
    dead <- numeric(16 * cells_per_mb)
    invisible(gc())
    report <- gc()
    limit <- ceiling(report["Vcells", "gc trigger"] / cells_per_mb)
    cells <- as.integer((limit + 8) * cells_per_mb - report["Vcells", "used"])
    stopifnot(mem.maxVSize(limit) == limit)
    young <- numeric(2 * cells_per_mb)
    rm(dead, young)
    value <- if (map) mtlapply(cells, numeric)[[1L]]
             else wait(background(numeric, cells))
    stopifnot(length(value) == cells, value[[cells]] == 0,
              gc(full = FALSE)["Vcells", "gc trigger"] <= limit * cells_per_mb)
    rm(value)
    invisible(gc())
}
cat("Unreachable older vectors are reclaimed before enforcing the heap limit\n")

# Publishing two distinct vectors would exceed the limit. Keep the
# earlier write intact and count a shared vector only once.
cells <- as.integer((limit / 2 + 4) * cells_per_mb)
writer <- background({
    target$value <- 42L
    target$value <- list(numeric(cells), numeric(cells))
    TRUE
})
failed <- tryCatch(wait(writer), error = identity)
stopifnot(inherits(failed, "thread_error"),
          grepl("mem.maxVSize()", conditionMessage(failed), fixed = TRUE),
          identical(thread_status(writer), "failed"),
          identical(target$value, 42L))
writer <- background({
    x <- numeric(cells)
    private <- numeric(cells)
    message <- tryCatch({
        target$value <- list(x, private)
        NULL
    }, error = conditionMessage)
    stopifnot(grepl("mem.maxVSize()", message, fixed = TRUE),
              identical(target$value, 42L))
    target$value <- list(x, x)
    private[[1L]] == 0
})
stopifnot(identical(wait(writer), TRUE), length(target$value[[1L]]) == cells,
          identical(target$value[[1L]], target$value[[2L]]),
          gc()["Vcells", "gc trigger"] <= limit * cells_per_mb)
cat("A failed shared write leaves the previous binding intact\n")
