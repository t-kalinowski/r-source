# The driver sends these lines to the interactive prompt. Answer c to
# keep the current job, then abort a second quit with an error in .Last.
release <- FALSE
job <- background({ while (!release) {} ; 41L })
while (thread_status(job) == "queued") thread_poll()
quit(save = "ask")
c
release <- TRUE
first <- wait(job)
.Last <- function() {
    ran.last <<- TRUE
    stop("expected error in .Last")
}
quit(save = "no")
second <- wait(background(42L))
{
    stopifnot(interactive(), ran.last, identical(first, 41L), identical(second, 42L))
    cat("\nPASS quit_cancel\n")
}
quit(save = "no", runLast = FALSE)
