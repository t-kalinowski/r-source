# Serve real loopback requests with the two patched packages in one R process.
library(shiny)
library(plumber)
options(threads = 4L)
# The server, Shiny, request handlers and hooks all read the same vector.
rows <- seq_len(1024^2) + 0
slow <- NULL
blockers <- NULL
remaining <- 0L
shiny_input <- NULL
rendered <- NULL
done <- FALSE
compute <- function(i) list(id = i, total = rows[[i]] * 2)
annotate <- function(x) {
    x$via_hook <- rows[[x$id]] + 1
    x
}
square <- function(i) list(pid = Sys.getpid(), value = i * as.integer(rows[[i]]))
task <- ExtendedTask$new(function(n) background(square, n))
text <- renderText({
    background(function(i) paste0("row-", rows[[i]]), shiny_input)
})
read_row <- function(i) rows[[i]]
respond <- function(x, id) {
    if (id %% 11L == 0L)
        stop(errorCondition("bad observation", id = id, class = "bad_observation"))
    list(pid = Sys.getpid(), id = id, value = x + 1L)
}
api <- pr() |>
    pr_set_serializer(serializer_json(auto_unbox = TRUE)) |>
    pr_hook("preserialize", function(value) {
        if (is.list(value) && !is.null(value$id) && is.null(value$error))
            return(background(annotate, value))
        value
    }) |>
    pr_get("/busy", function() {
        slow <<- background(repeat {})
        cat("BUSY\n")
        flush(stdout())
        slow
    }) |>
    pr_get("/square", function(n) {
        background(square, as.integer(n))
    }) |>
    pr_get("/live", function(id) background(compute, as.integer(id))) |>
    pr_get("/hold", function(n, start) {
        stopifnot(is.null(blockers), is.null(shiny_input), !resolved(slow))
        blockers <<- lapply(1:3, function(i) background(repeat {}))
        remaining <<- as.integer(n)
        shiny_input <<- as.integer(start)
        task$invoke(shiny_input)
        promises::then(isolate(text()), function(value) rendered <<- value)
        TRUE
    }) |>
    pr_get("/work", function(n) {
        id <- as.integer(n)
        item <- background(read_row, id)
        scaled <- base::then(item, `*`, 4L)
        result <- base::then(scaled, respond, id)
        remaining <<- remaining - 1L
        if (remaining == 0L) {
            cat("QUEUED\n")
            flush(stdout())
        }
        result
    }) |>
    pr_get("/release", function() {
        invisible(gc())
        usage <- thread_info()["pending"]
        stopifnot(remaining == 0L, all(vapply(blockers, cancel, FALSE)))
        blockers <<- NULL
        usage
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
    if (!is.null(rendered) && isolate(task$status()) != "running") {
        result <- isolate(task$result())
        stopifnot(identical(result$pid, Sys.getpid()),
                  identical(result$value, shiny_input * shiny_input), !resolved(slow))
        cat("SHINY", result$value, rendered, "\n")
        flush(stdout())
        shiny_input <- NULL
        rendered <- NULL
    }
}
httpuv::stopServer(server)
stopifnot(thread_status(slow) == "cancelled", thread_info()$pending == 0L)
rm(slow, task, text, api, server)
invisible(gc())
thread_poll()
stopifnot(thread_info()$live_tasks == 0L, identical(rows, seq_len(1024^2) + 0))
