options(threads = 1L, warn = 2)
state <- function() list(geterrmessage(), gcinfo(FALSE), gctorture2(0L), gc.time(FALSE))
fresh <- wait(background(state()))
stopifnot(identical(fresh, list("", FALSE, 0L, numeric(5L))))
dirty <- function() {
    try(stop("private error message"), silent = TRUE)
    gcinfo(TRUE)
    gctorture2(1000000L)
    gc.time(TRUE)
    gc()
    geterrmessage()
}
message <- wait(background(dirty()))
stopifnot(grepl("private error message", message, fixed = TRUE),
          identical(wait(background(state())), fresh))
for (fun in list(function() { dirty(); stop("after") },
                 function() { dirty(); structure(1, class = "unknown") })) {
    problem <- tryCatch(wait(background(fun())), error = identity)
    stopifnot(inherits(problem, "thread_error"),
              identical(wait(background(state())), fresh))
}
busy <- background({ dirty(); repeat {} })
while (thread_status(busy) == "queued") {}
stopifnot(cancel(busy), inherits(try(wait(busy), silent = TRUE), "try-error"),
          identical(wait(background(state())), fresh))
cat("Reused worker error messages, GC controls and accounting are job-local\n")
