# Serve real loopback requests with the two patched packages in one R process.
library(shiny)
library(plumber)
options(threads = 2L)
slow <- NULL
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
    pr_get("/cancel", function() cancel(slow)) |>
    pr_set_error(function(req, res, err) {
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
while (!done) httpuv::service(1000)
httpuv::stopServer(server)
stopifnot(thread_status(slow) == "cancelled", thread_info()$pending == 0L)
