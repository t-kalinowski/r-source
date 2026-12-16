options(threads = 3L, threads.direct = TRUE, warn = 2)
d <- data.frame(y = 1:12, x = seq(-1, 1, length.out = 12L),
                g = gl(3, 4), b = c(TRUE, FALSE))
d$pair <- cbind(one = d$x, two = d$x^2)
contrasts(d$g) <- contr.sum(3L)
original <- unserialize(serialize(d, NULL))
forms <- list(y ~ x * g, y ~ g:b - 1, ~ x * b + g, ~ g * pair,
              ~ 0 + g * x, y ~ x + b + x:b, y ~ 1)
design <- function(f) model.matrix(f, d)
expected <- lapply(forms, design)
for (fun in list(design, compiler::cmpfun(design))) {
    result <- mtlapply(forms, fun)
    invisible(gc())
    stopifnot(identical(result, expected), identical(d, original))
}
frame <- model.frame(forms[[1L]], d)
tt <- terms(frame)
job <- background(model.matrix, tt, frame)
stopifnot(identical(wait(job), model.matrix(tt, frame)),
          thread_info(job)[["native_calls"]] >= 1L,
          thread_info()$snapshot_workers == 0L)
cat("Model matrices, shared factors, contrasts and interactions passed\n")
