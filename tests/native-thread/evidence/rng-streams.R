# A scheduling experiment for doc/native-thread-rng.md. Run on stock
# Unix R with Rscript --vanilla. No changes to the threaded runtime.
library(parallel)
set.seed(1L, "L'Ecuyer-CMRG", "Inversion", "Rejection")
cmrg <- .Random.seed[1L]

# Model one reservation. Precompute all element states for simplicity.
reserve <- function(n) {
    m <- rep(c(4294967087, 4294944443), each = 3L)
    word <- 1 + floor(runif(6L) * (m - 1))
    word[word >= 2^31] <- word[word >= 2^31] - 2^32
    word[word == -2^31] <- NA_integer_  # same 32-bit representation
    state <- c(cmrg, as.integer(word))
    states <- vector("list", n)
    for (i in seq_len(n)) {
        state <- nextRNGStream(state)
        states[[i]] <- state
    }
    states
}

# Use separate processes to stand in for private generators. For one
# process we restore the session state after each call. Use Inversion
# throughout as .Random.seed alone cannot restore a Box-Muller spare.
with_stream <- function(state, expr) {
    caller <- .Random.seed
    on.exit(.Random.seed <<- caller)
    .Random.seed <<- state
    force(expr)
}

minutes <- faithful$waiting
bootstrap <- function(kind, workers, reverse = FALSE, preschedule = TRUE) {
    set.seed(73L, kind)
    states <- reserve(200L)
    ids <- seq_along(states)
    if (reverse) ids <- rev(ids)
    means <- mclapply(ids, function(i) with_stream(states[[i]], {
        if (i %% 5L == 0L) runif(i * 3L)  # vary consumption by position
        mean(sample(minutes, replace = TRUE))
    }), mc.cores = workers, mc.preschedule = preschedule, mc.set.seed = FALSE)
    stopifnot(all(vapply(means, is.numeric, logical(1))))
    list(means = means[order(ids)], after = runif(5))
}

# Compare all pairs, including the caller's next draws. Look for eight
# identical consecutive draws at any offset. This catches shifted copies
# of a stream, not more general statistical dependence.
overlap <- function(pair) {
    x <- pair[[1L]]
    y <- pair[[2L]]
    ii <- which(x %in% y)
    for (i in ii[ii <= length(x) - 7L]) {
        jj <- which(y == x[i])
        for (j in jj[jj <= length(y) - 7L])
            if (identical(x[i + 0:7], y[j + 0:7])) return(TRUE)
    }
    FALSE
}

# A jump from two nearby states preserves their offset.
set.seed(71, "L'Ecuyer-CMRG")
a <- nextRNGStream(.Random.seed)
invisible(runif(2))
b <- nextRNGStream(.Random.seed)
x <- with_stream(a, runif(1000))
y <- with_stream(b, runif(1000))
stopifnot(overlap(list(x, y)), identical(x[3:1000], y[1:998]))

successive_calls <- function() {
    starts <- lapply(1:8, function(i) reserve(12L))
    child <- lapply(do.call(c, starts), function(s) with_stream(s, runif(1000)))
    c(list(runif(1000)), child)
}

for (kind in c("Mersenne-Twister", "L'Ecuyer-CMRG")) {
    ref <- bootstrap(kind, 1L)
    for (w in c(2L, 4L, 8L))
        stopifnot(identical(ref, bootstrap(kind, w, reverse = TRUE)))
    stopifnot(identical(ref, bootstrap(kind, 4L, preschedule = FALSE)))
    cat(kind, "matched 200 bootstrap results and five subsequent draws.\n")

    set.seed(71, kind)
    parent <- .Random.seed
    draws <- successive_calls()
    if (kind == "L'Ecuyer-CMRG") {
        # Include a second caller given the next stream by another backend.
        .Random.seed <- nextRNGStream(parent)
        draws <- c(draws, successive_calls())
    }
    hits <- combn(draws, 2, overlap)
    cat(kind, sum(hits), "overlaps in", length(hits), "pairs.\n")
    stopifnot(!any(hits))
}
