options(threads = 3L, warn = 2)
df <- data.frame(x = seq(-1, 1, length.out = 150L),
                 group = factor(letters[1:3]),
                 success = rep(c(0, 1, 1, 0, 1), 30),
                 count = rep(c(1, 2, 5, 8, 3), 30))
test <- df[1:8, c("x", "group")]
fit <- function(i) {
    if (i %% 2L)
        stats::glm(success ~ x + group, df, family = stats::binomial())
    else
        stats::glm(count ~ x + group, df, family = stats::poisson())
}
report <- function(model) {
    list(stats::coef(model), summary(model)$coefficients,
         stats::predict(model, test, type = "response"),
         model$family$linkinv(model$linear.predictors))
}
for (i in 1:2) {
    model <- fit(i)
    expected <- report(model)
    job <- background(fit(i))
    next_job <- then(job, report)
    got <- wait(job)
    stopifnot(identical(class(got), class(model)), identical(report(got), expected),
              identical(wait(next_job), expected),
              identical(wait(background(report(model))), expected),
              identical(wait(background(summary(model)))$coefficients, expected[[2L]]))
}
run <- function(i) report(fit(i))
reference <- lapply(1:12, run)
stopifnot(identical(mtlapply(1:12, run), reference),
          identical(mtlapply(1:12, compiler::cmpfun(run)), reference))

# The binomial deviance routine writes a new result. It must not need
# writable pointers to the shared fitted probabilities and weights.
prob <- rep(c(.2, .7), 2000L)
w <- rep(c(1, 2), 2000L)
observed <- as.double(prob > .5)
names(prob) <- names(observed) <- rep(c("a", "b"), 2000L)
transform <- function() {
    family <- stats::binomial()
    list(family$dev.resids(observed, prob, w), family$linkfun(prob),
         family$linkinv(prob), family$mu.eta(prob))
}
job <- background(transform())
answer <- wait(job)
stopifnot(identical(answer, transform()),
          all(vapply(answer, function(x) identical(names(x), names(prob)), TRUE)),
          thread_info(job)[["worker_copy_bytes"]] == 0)
cat("Binomial and Poisson fits, predictions and family callbacks passed\n")
