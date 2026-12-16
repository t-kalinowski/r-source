options(threads = 3L, threads.direct = TRUE, warn = 2)
d <- data.frame(y = c(1:4, NA, 6:12), x = 12:1, g = gl(3, 4), w = seq(2, 24, 2))
attr(d$x, "units") <- "metres"
original <- unserialize(serialize(d, NULL))
form <- y ~ x + g
frame <- function(n) {
    # Return the original terms environment and preserve attributes
    # across both native callbacks into the evaluator.
    dropped <- 0L
    omit <- function(frame) {
        keep <- !is.na(frame$y)
        dropped <<- sum(!keep)
        frame[keep, , drop = FALSE]
    }
    list(do.call(model.frame, list(formula = form, data = d, subset = d$x > n,
                                   weights = quote(w), na.action = omit)),
         dropped, model.frame(form, d, na.action = na.pass),
         model.frame(form, d, na.action = "na.omit"))
}
inputs <- 1:8
expected <- lapply(inputs, frame)
for (fun in list(frame, compiler::cmpfun(frame))) {
    answer <- mtlapply(inputs, fun)
    invisible(gc())
    stopifnot(identical(answer, expected), identical(d, original))
}
test <- function() {
    gctorture(TRUE)
    on.exit(gctorture(FALSE))
    frame(3L)
}
stopifnot(identical(wait(background(test)), expected[[3L]]))
failure <- function() tryCatch(model.frame(form, d, na.action = na.fail),
                               error = conditionMessage)
stopifnot(identical(wait(background(failure)), failure()),
          thread_info()$snapshot_workers == 0L)
cat("Model frames, row selection, worker callbacks and recovery passed\n")
