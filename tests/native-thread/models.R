options(threads = 3L, warn = 2)
data <- data.frame(x = seq(-1, 1, length.out = 120L), group = factor(letters[1:3]))
data$y <- sin(data$x) + as.integer(data$group)
data$y[3] <- NA_real_
data$weight <- rep(c(1, 2), 60)
newdata <- data[1:5, c("x", "group")]

fit <- function(i)
    stats::lm(y ~ x + group, data = data, subset = x > i / 100 - 1,
              weights = weight, na.action = stats::na.omit)
extract <- function(i) {
    model <- fit(i)
    list(stats::coef(model), model$residuals, model$rank, stats::predict(model, newdata))
}
expected <- lapply(1:8, extract)
for (fun in list(extract, compiler::cmpfun(extract)))
    stopifnot(identical(mtlapply(1:8, fun), expected))

# The caller can use the returned model with ordinary serial methods.
job <- background(fit(1L))
model <- wait(job)
stopifnot(inherits(model, "lm"), identical(coef(model), expected[[1L]][[1L]]),
          identical(predict(model, newdata), expected[[1L]][[4L]]),
          identical(wait(background(summary(model)))$coefficients, summary(model)$coefficients),
          identical(summary(model)$coefficients, summary(fit(1L))$coefficients))
again <- then(job, function(model) stats::predict(model, newdata))
stopifnot(identical(wait(again), expected[[1L]][[4L]]))

# A direct fit uses the actual formula environment. Order the change
# before the first lookup. A snapshot keeps the captured transformation.
scale_x <- function(x) 3 * x
form <- y ~ scale_x(x)
direct <- isTRUE(getOption("threads.direct"))
if (direct) {
    ready <- FALSE
    future <- background({
        while (!ready) {}
        stats::lm(form, data)
    })
    scale_x <- function(x) 100 * x
    ready <- TRUE
    reference <- stats::lm(form, data)
    prediction <- predict(reference, newdata)
} else {
    reference <- stats::lm(form, data)
    prediction <- predict(reference, newdata)
    future <- background(stats::lm(form, data))
    scale_x <- function(x) 100 * x
}
model <- wait(future)
stopifnot(identical(coef(model), coef(reference)),
          identical(predict(model, newdata), prediction),
          identical(environment(form)$scale_x(1), 100),
          identical(environment(terms(model))$scale_x(1), if (direct) 100 else 3))
if (direct) {
    stopifnot(identical(environment(terms(model)), environment(form)))
    scale_x <- function(x) 4 * x
    invisible(gc())
    stopifnot(identical(predict(model, newdata), predict(reference, newdata)),
              !identical(predict(model, newdata), prediction))
}
stopifnot(identical(wait(background(stats::complete.cases(data))), complete.cases(data)))
v <- rep(c(0, 1, NA, 4, NaN, 7, Inf), 80L)
m <- matrix(v, ncol = 2L)
cases <- list(i = as.integer(seq_along(v) %% 9), x = v, b = v > 1,
              z = v + 3i, s = rep(c("ok", NA_character_), length.out = length(v)))
for (value in list(v, m, cases, data, data[, FALSE])) {
    job <- background(stats::complete.cases(value))
    stopifnot(identical(wait(job), stats::complete.cases(value)),
              thread_info(job)[["worker_copy_bytes"]] == 0)
}

# Both external interfaces use the same registration type. A worker
# must check the calling convention before entering the native routine.
for (fn in list(function() .External2(stats:::C_compcases, 1:3),
                function() .External(stats:::C_modelmatrix, NULL, data),
                function() .External(stats:::C_termsform, form),
                function() .External2(stats:::C_optim, NULL))) {
    for (fun in list(fn, compiler::cmpfun(fn))) {
        problem <- tryCatch(wait(background(fun())), error = identity)
        stopifnot(inherits(problem, "thread_error"))
    }
}
stopifnot(identical(wait(background(stats::complete.cases(1:3))), rep(TRUE, 3L)))
cat("Formula fits, lexical transforms, prediction and returned models passed\n")
