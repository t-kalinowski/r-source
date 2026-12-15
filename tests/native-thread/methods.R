options(warn = 2, threads = 2L)
x <- c(2L, 1L, 1L, NA_integer_, 3L)
stopifnot(identical(wait(background(mean(x, na.rm = TRUE))), mean(x, na.rm = TRUE)),
          identical(wait(background(sort(x))), sort(x)),
          identical(wait(background(unique(x))), unique(x)),
          identical(mtlapply(list(x, x), mean, na.rm = TRUE), lapply(list(x, x), mean, na.rm = TRUE)))

# Base S3 values keep their attributes and participate in dispatch.
f <- factor(c("bee", "ant", "bee", NA), levels = c("bee", "ant"))
d <- as.Date("2026-10-29") + 0:3
df <- data.frame(day = d, id = f, n = 1:4)
stopifnot(identical(wait(background(data.frame(day = d, id = f, n = 1:4))), df),
          identical(wait(background(ordered(letters[1:3]))), ordered(letters[1:3])))
stopifnot(identical(wait(background(df)), df),
          identical(wait(background(df[2:4, c("id", "day")])), df[2:4, c("id", "day")]),
          identical(wait(background(as.character(f))), as.character(f)),
          identical(wait(background(d + 2L)), d + 2L),
          identical(wait(background(df$n + 1)), df$n + 1))
changed <- wait(background({
    out <- df
    out$n[1L] <- 90L
    out
}))
stopifnot(changed$n[[1L]] == 90L, df$n[[1L]] == 1L)

# Methods defined locally live only for this evaluation.
options(threads = 1L)
stopifnot(identical(wait(background({
    label <- function(x) UseMethod("label")
    label.factor <- function(x) "private"
    label(f)
})), "private"))
err <- try(wait(background({
    label <- function(x) UseMethod("label")
    label(f)
})), silent = TRUE)
stopifnot(inherits(err, "try-error"), grepl("no applicable method", err))
bad <- structure(1, class = "application_class")
stopifnot(inherits(try(background(bad), silent = TRUE), "try-error"))
stopifnot(identical(wait(background({
    local <- 9L
    eval(quote(local + 2L))
})), 11L))
forbidden <- try(wait(background(eval(quote(options(digits = 5L))))), silent = TRUE)
stopifnot(inherits(forbidden, "try-error"), grepl("primitive 'options'", forbidden))
locked <- try(wait(background({
    table <- base:::.__S3MethodsTable__.
    table$mean.default <- function(x, ...) 1
})), silent = TRUE)
stopifnot(inherits(locked, "try-error"), grepl("locked", locked),
          identical(wait(background(mean(1:5))), 3))
cat("Base S3 values, dispatch, private methods and isolation passed\n")
