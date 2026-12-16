options(threads = 3L, threads.direct = TRUE, warn = 2)
d <- data.frame(y = 1:8, x = 2:9, z = 4:11, g = gl(2, 4), id = 8:1)
forms <- list(y ~ x * g - 1, y ~ . - id, ~ x:z + I(y^2),
              y ~ x + offset(z), ~ (x + z + g)^2, y ~ 0,
              y ~ g / x + z %in% g, y ~ x * z - x:z, ~ x + x)
extract <- function(f) {
    list(terms(f, "I", data = d), terms(f, data = d, keep.order = TRUE))
}
check <- function(fun, input) {
    expected <- lapply(input, fun)
    for (fn in list(fun, compiler::cmpfun(fun))) {
        got <- mtlapply(input, fn)
        invisible(gc())
        stopifnot(identical(got, expected))
    }
}
check(extract, forms)
wide <- as.data.frame(matrix(0, 2L, 70L))
check(function(f) terms(f, data = wide), list(~ ., V1 ~ . - V4, ~ V1 * V70 + .))

bad <- function() tryCatch(terms(~ x^0), error = conditionMessage)
stopifnot(identical(wait(background(bad)), bad()))
torture <- function(f) {
    gctorture(TRUE)
    on.exit(gctorture(FALSE))
    extract(f)
}
jobs <- lapply(forms[1:3], function(f) background(torture, f))
for (i in seq_along(jobs)) {
    expected <- extract(forms[[i]])
    invisible(gc())
    stopifnot(identical(wait(jobs[[i]]), expected),
              thread_info(jobs[[i]])[["collections"]] > 0L)
}
stopifnot(thread_info()$snapshot_workers == 0L)
cat("Shared formulas, term expansion and private GC passed\n")
