# Load existing package binaries unchanged. Exercise the same public
# operations on stock R and while a detached worker is evaluating R code.
options(warn = 2)
concurrent <- identical(commandArgs(trailingOnly = TRUE), "concurrent")
if (concurrent) {
    options(threads = 2L, threads.direct = FALSE)
    busy <- background(repeat {}, shared = FALSE)
    while (thread_status(busy) == "queued") {}
}

library(Matrix)
library(MASS)
library(survival)
library(rpart)
library(mgcv)
library(dplyr)

m <- Matrix::sparseMatrix(i = 1:30, j = 1:30, x = 2)
stopifnot(identical(as.numeric(solve(m, rep(2, 30))), rep(1, 30)))
x <- matrix(seq_len(40L), 10L)
stopifnot(isTRUE(all.equal(x %*% MASS::ginv(x) %*% x, x)))
patients <- data.frame(time = 1:6, status = c(1, 0, 1, 1, 0, 1))
fit <- survival::survfit(Surv(time, status) ~ 1, data = patients)
stopifnot(identical(fit$n, 6L), tail(fit$surv, 1L) == 0)

df <- data.frame(x = seq_len(60L), group = rep(1:2, 30))
df$y <- sin(df$x / 20)
tree <- rpart::rpart(y ~ x, df, control = rpart::rpart.control(xval = 0L))
smooth <- mgcv::gam(y ~ s(x), data = df)
stopifnot(length(predict(tree, df)) == nrow(df),
          max(abs(df$y - predict(smooth, df))) < 0.01)
sums <- dplyr::summarise(dplyr::group_by(df, group), total = sum(x))
stopifnot(identical(sums$total, c(900L, 930L)))

if (concurrent) {
    stopifnot(thread_status(busy) == "running")
    # A native reference write changes both aliases on the caller.
    # The submitted column keeps its value from before that write.
    dt <- data.table::data.table(n = rep(3, 100000L))
    numbers <- dt$n
    frozen <- background(numbers)
    data.table::set(dt, i = 1L, j = "n", value = 99)
    stopifnot(thread_info(frozen)[["input_shared_bytes"]] == 8 * length(numbers),
              dt$n[1L] == 99, numbers[1L] == 99, wait(frozen)[1L] == 3, cancel(busy))
    problem <- tryCatch(wait(busy), error = identity)
    stopifnot(inherits(problem, "thread_cancelled"),
              identical(wait(background(stats::coef(stats::lm(y ~ x, df)))),
                        stats::coef(stats::lm(y ~ x, df))))
}
packages <- c("Matrix", "MASS", "survival", "rpart", "mgcv", "nlme", "dplyr",
              "data.table")
print(vapply(packages, function(p) as.character(packageVersion(p)), ""))
cat("Existing library numerical, modeling and grouped-data operations passed\n")
