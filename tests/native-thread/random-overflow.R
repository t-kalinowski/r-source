# The first draw above INT_MAX changes an in-progress integer vector
# into a double vector. Only its initialized prefix may be read.
options(warn = 2)
set.seed(987L)
x <- c(3, NA, 2^33, 4, 5)
poisson <- suppressWarnings(rpois(5L, c(0, NA, 2^33, 0, 0)))
stopifnot(identical(poisson[-3L], c(0, NA, 0, 0)), poisson[3] > 2^31,
          identical(suppressWarnings(rbinom(5L, x, 1)), x),
          identical(suppressWarnings(rhyper(5L, x, 0, x)), x))
