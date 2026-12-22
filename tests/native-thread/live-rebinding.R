# A collector must preserve both sides of a handoff even if the last
# public reference is removed while both workers are parked.
options(threads = 4L, warn = 2L)
invisible(compiler::enableJIT(0L))

publish <- function(box, gate) {
    vec <- rep(1.5, 65536L)
    env <- new.env(parent = emptyenv())
    env$self <- env
    env$z <- 7L
    box$data <- list(child = env, vec = vec)
    wait(gate)
    invisible(gc())
    vec[[1L]] <- 4.5
    list(env, vec)
}
read <- function(box, gate) {
    held <- box$data
    wait(gate)
    invisible(gc())
    list(held, box$data)
}
park <- function(f) {
    while (!resolved(f) && !thread_info(f)[["waiting"]]) thread_poll()
    stopifnot(thread_info(f)[["waiting"]] == 1L)
}
for (fn in list(publish, compiler::cmpfun(publish))) {
    box <- new.env(parent = emptyenv())
    go <- FALSE
    gate <- background({ while (!go) {} ; TRUE })
    writer <- background(fn, box, gate)
    park(writer)
    reader <- background(read, box, gate)
    park(reader)
    rm(data, envir = box)
    invisible(gc(full = FALSE))
    invisible(gc())
    box$data <- 42L
    go <- TRUE
    a <- wait(writer)
    b <- wait(reader)
    rm(writer, reader, gate)
    invisible(gc())
    stopifnot(identical(a[[1L]], b[[1L]]$child),
              identical(a[[1L]]$self, a[[1L]]), identical(a[[1L]]$z, 7L),
              identical(a[[2L]], c(4.5, rep(1.5, 65535L))),
              identical(b[[1L]]$vec, rep(1.5, 65536L)), identical(b[[2L]], 42L))
}

# Any writer may win. Every value seen by a reader must be a whole
# published object. Grow a second set of bindings in the same hash table
# and let private collections recycle the remaining slots on mixed pages.
race <- function(id, box, n) {
    for (i in seq_len(n)) {
        k <- id * n + i
        box$current <- list(k = k, value = rep(k, 64L))
        row <- box$current
        if (!identical(row$value, rep(row$k, 64L))) stop("incomplete row")
        box[[paste0("item", k)]] <- k
        if (i %% 16L == 0L) invisible(gc())
    }
    TRUE
}
for (fn in list(race, compiler::cmpfun(race))) {
    n <- 64L
    box <- new.env(hash = TRUE, parent = emptyenv(), size = 3L)
    jobs <- lapply(0:3, function(i) background(fn, i, box, n))
    stopifnot(all(vapply(jobs, wait, FALSE)))
    rm(jobs)
    invisible(gc())
    keys <- seq_len(4L * n)
    stopifnot(box$current$k %in% keys, identical(box$current$value, rep(box$current$k, 64L)),
              identical(unname(unlist(mget(paste0("item", keys), box))), keys))
}
# The pending-assignment bit on the binding of 'gate' shares a word with
# the active-binding bit. Read that binding throughout each replacement.
for (compiled in c(FALSE, TRUE)) {
    gate <- new.env(parent = emptyenv())
    gate$step <- 0L
    gate$seen <- 0L
    advance <- quote({
        for (step in 1:100) {
            gate$step <- step
            while (gate$seen != step) thread_poll()
        }
    })
    if (compiled) advance <- compiler::compile(advance)
    job <- background({
        for (i in 1:100) {
            while (gate$step != i) {}
            gate$seen <- i
        }
        gate$step
    })
    eval(advance, globalenv())
    stopifnot(identical(wait(job), 100L))
}
cat("Concurrent readers, publishers, rebinding and hash growth passed\n")
