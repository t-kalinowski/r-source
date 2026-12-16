options(threads = 3L, threads.direct = TRUE, warn = 2)
library(threadpolicy)

# The registered QR solver overwrites the design and its work vectors.
# Keep independent originals so a write through a borrowed alias is visible.
z <- seq(-1, 1, length.out = 200L)
x <- cbind(constant = 1, z, square = z^2)
y <- 1 + 2 * z + sin(z)
design <- x + 0
response <- y + 0
w <- rep(c(0, 1, 1.25, .75), 50L)
rank.deficient <- cbind(x, another = z)
multi <- cbind(y, cos(z))
fit <- function(x, y) {
    list(stats::.lm.fit(x, y), stats::lm.fit(x, y), stats::lm.wfit(x, y, w))
}
for (f in list(fit, compiler::cmpfun(fit))) {
    jobs <- list(background(f, x, y), background(f, rank.deficient, multi),
                 background(f, x, multi))
    invisible(gc())
    stopifnot(identical(lapply(jobs, wait),
                        list(f(design, response), f(rank.deficient, multi), f(design, multi))),
              identical(x, design), identical(y, response),
              all(vapply(jobs, function(j) thread_info(j)[["native_calls"]] == 3, TRUE)))
}
stopifnot(identical(mtlapply(1:9, function(i) lm.fit(x, y + i)),
                    lapply(1:9, function(i) lm.fit(x, y + i))))

stress <- function(x, y) {
    gctorture(TRUE)
    stats::.lm.fit(x, y)
}
compact <- as.double(seq_along(y))
result <- wait(background(stress, x, compact))
stopifnot(!native_materialized(compact), identical(result, stats::.lm.fit(x, compact)))
bad <- tryCatch(wait(background(stats::lm.fit(rank.deficient, y, singular.ok = FALSE))),
                error = identity)
stopifnot(inherits(bad, "thread_error"), grepl("singular fit", conditionMessage(bad)),
          thread_info()$snapshot_workers == 0L)
cat("Direct QR fits, multiple responses, zero weights and private scratch space passed\n")
