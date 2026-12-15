# Serve real loopback requests with the two patched packages in one R process.
library(shiny)
library(plumber)
options(threads = 4L)
slow <- NULL
blockers <- NULL
remaining <- 0L
shiny_input <- NULL
done <- FALSE
task <- ExtendedTask$new(function(n) {
    background(list(pid = Sys.getpid(), value = n * n), shared = FALSE)
})
api <- pr() |>
    pr_set_serializer(serializer_json(auto_unbox = TRUE)) |>
    pr_get("/busy", function() {
        slow <<- background(repeat {}, shared = FALSE)
        cat("BUSY\n")
        flush(stdout())
        slow
    }) |>
    pr_get("/square", function(n) {
        background(list(pid = Sys.getpid(), value = as.integer(n)^2), shared = FALSE)
    }) |>
    pr_get("/hold", function(n, start) {
        stopifnot(is.null(blockers), is.null(shiny_input), !resolved(slow))
        blockers <<- lapply(1:3, function(i) background(repeat {}, shared = FALSE))
        remaining <<- as.integer(n)
        shiny_input <<- as.integer(start)
        task$invoke(shiny_input)
        TRUE
    }) |>
    pr_get("/work", function(n) {
        id <- as.integer(n)
        left <- background(id + 1L, shared = FALSE)
        right <- background(id * 3L, shared = FALSE)
        result <- background({
            value <- wait(left) + wait(right)
            if (id %% 11L == 0L)
                stop(errorCondition("bad observation", id = id, class = "bad_observation"))
            list(pid = Sys.getpid(), id = id, value = value)
        }, shared = FALSE)
        remaining <<- remaining - 1L
        if (remaining == 0L) {
            cat("QUEUED\n")
            flush(stdout())
        }
        result
    }) |>
    pr_get("/release", function() {
        count <- thread_info()$pending
        stopifnot(remaining == 0L, all(vapply(blockers, cancel, FALSE)))
        blockers <<- NULL
        count
    }) |>
    pr_get("/cancel", function() cancel(slow)) |>
    pr_set_error(function(req, res, err) {
        if (inherits(err, "bad_observation")) {
            res$status <- 422L
            return(list(id = err$id, error = conditionMessage(err)))
        }
        res$status <- 409L
        conditionMessage(err)
    })

port <- httpuv::randomPort()
server <- httpuv::startServer("127.0.0.1", port, api)
later::later_fd(function(ready) done <<- TRUE, readfds = 0L)
cat("READY", port, Sys.getpid(), "\n")
flush(stdout())
while (is.null(slow)) httpuv::service(1000)
# The corresponding HTTP request is still pending. Run a reactive consumer
# on the same main thread, using a separate worker on the same pool.
task$invoke(9L)
while (isolate(task$status()) == "running") httpuv::service(1000)
stopifnot(identical(isolate(task$result()), list(pid = Sys.getpid(), value = 81L)),
          !resolved(slow))
cat("SHINY\n")
flush(stdout())
while (!done) {
    httpuv::service(1000)
    if (!is.null(shiny_input) && isolate(task$status()) != "running") {
        result <- isolate(task$result())
        stopifnot(identical(result$pid, Sys.getpid()),
                  identical(result$value, shiny_input * shiny_input), !resolved(slow))
        cat("SHINY", result$value, "\n")
        flush(stdout())
        shiny_input <- NULL
    }
}
httpuv::stopServer(server)
stopifnot(thread_status(slow) == "cancelled", thread_info()$pending == 0L)
rm(slow, task, api, server)
invisible(gc())
thread_poll()
stopifnot(thread_info()$live_tasks == 0L, thread_info()$pinned_bytes == 0,
          thread_info()$snapshot_bytes == 0)
