options(threads = 4L, threads.direct = TRUE, warn = 2)
library(threadpolicy)

summaries <- function(x) {
    z <- complex(real = x, imaginary = 1:2)
    list(round(x), round(digits = 2L, x = x), signif(x), signif(x, 3L),
         cumsum(x), cumprod(x), cummin(x), cummax(x), atan2(x, 2),
         Re(z), Im(z), Mod(z), Arg(z), Conj(z), round(z, 3), signif(z),
         cumsum(z), cumprod(z))
}
data <- list(c(0.125, 1.375, -2, 1.125), c(0, -Inf, NaN, NA_real_),
             setNames(1:4, letters[1:4]), matrix(1:4, 2L), c(FALSE, NA, TRUE))
for (fun in list(summaries, compiler::cmpfun(summaries)))
    stopifnot(identical(mtlapply(data, fun), lapply(data, fun)))

special <- function(x) {
    list(beta(x, 3), lbeta(x, 3), choose(x, 2), lchoose(x, 1),
         psigamma(x, 2), besselJ(x, 1), besselY(x, 2),
         besselI(x, 1), besselK(x, 2))
}
x <- as.double(1:80)
jobs <- lapply(1:8, function(i) background(special, x))
results <- lapply(jobs, wait)
stopifnot(!native_materialized(x), identical(results, rep(list(special(x)), 8L)))

stress <- function(x) {
    gctorture(TRUE)
    complex(real = x, imaginary = x)
}
x <- as.double(1:100)
stopifnot(identical(wait(background(stress, x)), complex(real = x, imaginary = x)),
          thread_info()$snapshot_workers == 0L)
cat("Cumulative, complex and two-argument math on shared inputs passed\n")
