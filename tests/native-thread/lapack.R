options(threads = 3L, warn = 2)
z <- seq_len(64L)
a <- crossprod(matrix(sin(z), 8L)) + diag(8L)
b <- a + 0i
b[2L, 4L] <- b[2L, 4L] + .25i
b[4L, 2L] <- Conj(b[2L, 4L])
# Both qr.qy and qr.qty overwrite their LAPACK right-hand sides.
# Even in serial evaluation those workspaces must be private copies.
original <- b + 0i
q <- qr(b)
for (op in list(qr.qy, qr.qty)) {
    result <- op(q, b)
    stopifnot(identical(b, original))
    job <- background(b)
    stopifnot(identical(op(q, b), result), identical(wait(job), original))
}
work <- function(m) {
    q <- qr(m, LAPACK = TRUE)
    list(solve(m), svd(m), eigen(m, symmetric = TRUE), qr.coef(q, m),
         qr.qy(q, m), norm(m), rcond(m))
}
cases <- rep(list(a, b), 6L)
expected <- lapply(cases, work)
for (fun in list(work, compiler::cmpfun(work)))
    stopifnot(identical(mtlapply(cases, fun), expected))

# The solver may overwrite its own workspace. The workspace copy should
# read from the shared view without a second writable copy of the input.
for (m in list(a, b)) {
    job <- background(list(solve(m, m), norm(m), svd(m), eigen(m)$values,
                           qr(m, LAPACK = TRUE)$rank))
    value <- wait(job)
    stopifnot(identical(value, list(solve(m, m), norm(m), svd(m), eigen(m)$values,
                                     qr(m, LAPACK = TRUE)$rank)),
              thread_info(job)[["worker_copy_bytes"]] == 0)
}

stopifnot(identical(wait(background(list(chol2inv(chol(a)), det(a)))),
                    list(chol2inv(chol(a)), det(a))))
problem <- tryCatch(wait(background(solve(matrix(0, 4L, 4L)))), error = identity)
stopifnot(inherits(problem, "thread_error"),
          grepl("singular", conditionMessage(problem), fixed = TRUE))
df <- data.frame(x = z, y = sin(z))
summarize <- function(i) summary(stats::lm(y ~ x, data = df, subset = x > i))$coefficients
stopifnot(identical(mtlapply(1:12, summarize), lapply(1:12, summarize)))
cat("Real and complex LAPACK, model summaries and recovery after singular solves passed\n")
