# Serve real loopback requests with the two patched packages in one R process.
library(shiny)
library(plumber)
options(threads = 4L)
# Take one detached snapshot for the server. Requests depend on this
# immutable result, even when they arrive from an unaudited native callback.
rows <- seq_len(1024^2) + 0
live_rows <- rows
dataset <- background(rows, shared = FALSE)
rows[] <- -1
rm(rows)
invisible(gc())
slow <- NULL
blockers <- NULL
remaining <- 0L
shiny_input <- NULL
rendered <- NULL
done <- FALSE
compute <- function(i) list(id = i, total = live_rows[[i]] * 2)
annotate <- function(x) {
    x$via_hook <- live_rows[[x$id]] + 1
    x
}
direct <- function(fun, x) {
    f <- background(fun, x)
    stopifnot(thread_info(f)[["direct"]] == 1,
              thread_info(f)[["input_snapshot_bytes"]] == 0)
    f
}
task <- ExtendedTask$new(function(n) {
    background(list(pid = Sys.getpid(), value = n * as.integer(wait(dataset)[n])),
               shared = FALSE)
})
text <- renderText({
    id <- shiny_input
    background(paste0("row-", wait(dataset)[id]), shared = FALSE)
})
api <- pr() |>
    pr_set_serializer(serializer_json(auto_unbox = TRUE)) |>
    pr_hook("preserialize", function(value) {
        if (is.list(value) && !is.null(value$total)) return(direct(annotate, value))
        if (!is.list(value) || is.null(value$id) || is.null(value$value))
            return(value)
        background({
            response <- value
            response$via_hook <- wait(dataset)[response$id] + 1
            response
        }, shared = FALSE)
    }) |>
    pr_get("/busy", function() {
        slow <<- background(repeat {}, shared = FALSE)
        cat("BUSY\n")
        flush(stdout())
        slow
    }) |>
    pr_get("/square", function(n) {
        background(list(pid = Sys.getpid(), value = as.integer(n)^2), shared = FALSE)
    }) |>
    pr_get("/live", function(id) direct(compute, as.integer(id))) |>
    pr_get("/hold", function(n, start) {
        stopifnot(is.null(blockers), is.null(shiny_input), !resolved(slow))
        blockers <<- lapply(1:3, function(i) background(repeat {}, shared = FALSE))
        remaining <<- as.integer(n)
        shiny_input <<- as.integer(start)
        task$invoke(shiny_input)
        promises::then(isolate(text()), function(value) rendered <<- value)
        TRUE
    }) |>
    pr_get("/work", function(n) {
        id <- as.integer(n)
        left <- background(wait(dataset)[id] + 1L, shared = FALSE)
        right <- background(wait(dataset)[id] * 3L, shared = FALSE)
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
        invisible(gc())
        usage <- thread_info()[c("pending", "snapshot_bytes")]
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
rm(slow, task, text, api, server, dataset)
invisible(gc())
thread_poll()
stopifnot(thread_info()$live_tasks == 0L, thread_info()$pinned_bytes == 0,
          thread_info()$snapshot_bytes == 0)
