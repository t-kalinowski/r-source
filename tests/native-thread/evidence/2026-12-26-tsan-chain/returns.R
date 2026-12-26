f <- function() return(1L)
for (i in seq_len(100000L)) stopifnot(identical(f(), 1L))
cat("Completed 100000 returns\n")
