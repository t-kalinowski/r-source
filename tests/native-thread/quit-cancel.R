# The driver sends these lines to the interactive prompt. Answer c to
# keep the current job, then abort subsequent quits with errors in .Last.
options(threads = 2L)
release <- FALSE
job <- background({ while (!release) {} ; 41L })
while (thread_status(job) == "queued") thread_poll()
quit(save = "ask")
c
release <- TRUE
first <- wait(job)
attempts <- 0L
.Last <- function() {
    attempts <<- attempts + 1L
    stop("expected error in .Last")
}
quit(save = "no")
second <- wait(background(42L))

# Both a normal map and a request under exclusive access must unwind
# before the session can finish new work and release the interrupted maps.
mtlapply(1L, function(i, y) y, y = quit(save = "no"))
read <- function(i, y) { invisible(parse(text = "1L")); y }
mtlapply(1L, read, y = quit(save = "no"))
third <- wait(background(43L))

# A serial map owns a random stream on its stack. A native callback
# must release its pause even if the session never waits for the job.
options(threads = 1L)
mtlapply(1L, function(i) quit(save = "no"))
fourth <- wait(background(44L))
library(threadpolicy)
native_callback(function() quit(save = "no"))

# An error in a coercion method must release the in-place replacement.
as.character.labels <- function(x, ...) quit(save = "no")
replace <- function() `names<-`(1:3, structure(1:3, class = "labels"))
replace()
last <- background(45L)
{
    stopifnot(interactive(), attempts == 6L, identical(first, 41L),
              identical(second, 42L), identical(third, 43L), identical(fourth, 44L))
    while (thread_info()$pending) thread_poll()
    stopifnot(identical(wait(last), 45L))
    cat("\nPASS quit_cancel\n")
}
quit(save = "no", runLast = FALSE)
