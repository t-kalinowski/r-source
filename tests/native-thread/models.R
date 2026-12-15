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
          identical(summary(model)$coefficients, summary(fit(1L))$coefficients))
again <- then(job, function(model) stats::predict(model, newdata))
stopifnot(identical(wait(again), expected[[1L]][[4L]]))

# A formula's environment is a lexical scope. Capture transformation
# functions without walking every object in the submitting environment.
scale_x <- function(x) 3 * x
form <- y ~ scale_x(x)
reference <- stats::lm(form, data)
prediction <- predict(reference, newdata)
future <- background(stats::lm(form, data))
scale_x <- function(x) 100 * x
model <- wait(future)
stopifnot(identical(coef(model), coef(reference)),
          identical(predict(model, newdata), prediction),
          identical(environment(form)$scale_x(1), 100),
          identical(environment(terms(model))$scale_x(1), 3))
stopifnot(identical(wait(background(stats::complete.cases(data))), complete.cases(data)))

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
cat("Formula fits, private transforms, prediction and returned models passed\n")
