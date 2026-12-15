options(threads = 2L, warn = 2)
# Reading a deferred string can populate its cache. A worker cannot install
# a pointer to its private storage in a session-owned ALTREP object.
first <- function(x) x[[1L]]
text <- as.character(seq_len(10000L))
message <- tryCatch(wait(background(first, text)), thread_error = conditionMessage)
stopifnot(grepl("ALTREP", message, fixed = TRUE))

danger <- function() .Call("unsupported")
message <- tryCatch(wait(background(danger)), thread_error = conditionMessage)
stopifnot(grepl(".Call", message, fixed = TRUE))
stopifnot(identical(wait(background(first, list(12L))), 12L))
cat("Shared ALTREP and native boundaries passed\n")
