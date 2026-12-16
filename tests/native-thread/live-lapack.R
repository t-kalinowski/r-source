options(threads = 3L, threads.direct = TRUE, warn = 2)
a <- crossprod(matrix(sin(1:64), 8L)) + diag(8L)
dimnames(a) <- list(letters[1:8], LETTERS[1:8])
b <- a + 0i
b[2L, 4L] <- b[2L, 4L] + .25i
b[4L, 2L] <- Conj(b[2L, 4L])
orig <- list(a + 0, b + 0i)

# The first worker call loads the session module. Keep the module
# alive even after control returns to R code in that job.
gate <- FALSE
run <- function(x) {
    y <- solve(x)
    while (!gate) {}
    y
}
job <- background(run, a)
while (!resolved(job) && !thread_info(job)[["native_calls"]]) thread_poll()
if (resolved(job)) wait(job)
path <- getLoadedDLLs()[["lapack"]][["path"]]
problem <- tryCatch(dyn.unload(path), error = conditionMessage)
stopifnot(grepl("in use by a worker", problem, fixed = TRUE))
gate <- TRUE
stopifnot(identical(wait(job), solve(a)))
dyn.unload(path)
stopifnot(!"lapack" %in% names(getLoadedDLLs()),
          identical(wait(background(chol(a, pivot = TRUE))), chol(a, pivot = TRUE)))

work <- function(x) {
    q <- qr(x, LAPACK = TRUE)
    list(solve(x, x), svd(x), eigen(x, symmetric = TRUE), eigen(x)$values,
         norm(x), rcond(x), qr.coef(q, x), qr.qy(q, x), qr.qty(q, x))
}
inputs <- rep(list(a, b), 4L)
expected <- lapply(inputs, work)
for (fun in list(work, compiler::cmpfun(work)))
    stopifnot(identical(mtlapply(inputs, fun), expected))
applyQ <- function(q, x) list(qr.qy(q, x), qr.qty(q, x), qr.coef(q, x))
for (x in list(a, b)) {
    q <- qr(x, LAPACK = TRUE)
    initial <- q$qr + 0
    jobs <- lapply(1:3, function(i) background(applyQ, q, x))
    invisible(gc())
    stopifnot(identical(lapply(jobs, wait), rep(list(applyQ(q, x)), 3L)),
              identical(q$qr, initial))
}
err <- tryCatch(wait(background(solve(matrix(0, 4L, 4L)))), error = identity)
stopifnot(inherits(err, "thread_error"), grepl("singular", conditionMessage(err)),
          identical(wait(background(list(chol2inv(chol(a)), det(a)))),
                    list(chol2inv(chol(a)), det(a))),
          identical(list(a, b), orig), thread_info()$snapshot_workers == 0L)
cat("Direct real and complex LAPACK, shared QR, cold loading and errors passed\n")
