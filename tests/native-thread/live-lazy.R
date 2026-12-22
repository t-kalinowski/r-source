options(threads = 3L, warn = 2)
invisible(loadNamespace("nativecompat"))

# Lazy data has its own package environment, distinct from the namespace.
# The first access is on a worker. The caller and qualified name see
# the same object after collection.
data_job <- background(mtcars)
dataset <- wait(data_job)
invisible(gc())
stopifnot(identical(dataset, datasets::mtcars),
          identical(wait(background(datasets::iris)), iris))

# Only the namespace was loaded on the caller. Both the export and
# its unexported helper are still promises when the calls are submitted.
use <- function(i) nativecompat::offset_value(i)
jobs <- lapply(1:6, function(i) background(use, i))
invisible(gc())
stopifnot(identical(lapply(jobs, wait), as.list(2L * (1:6) + 1L)),
          identical(wait(background(nativecompat::cold_export(12L))), 11L))

# Check this before formatting the first error forces the method table.
# A delayed S3 entry forwards to another binding in base.
triggered <- FALSE
original <- base::conditionMessage.condition
unlockBinding("conditionMessage.condition", baseenv())
delayedAssign("conditionMessage.condition", {
    triggered <<- TRUE
    function(c) "unexpected"
}, assign.env = baseenv())
lockBinding("conditionMessage.condition", baseenv())
answer <- wait(background(conditionMessage, errorCondition("test")))
unlockBinding("conditionMessage.condition", baseenv())
assign("conditionMessage.condition", original, envir = baseenv())
lockBinding("conditionMessage.condition", baseenv())
stopifnot(identical(answer, "unexpected"), triggered)

# User promises run in the worker's interpreter, including in a locked
# frame and with an expression that looks like a database fetch. Only
# the real host interpreter can poll its own worker pool.
triggered <- FALSE
fake <- new.env()
fake$lazyLoadDBfetch <- function(...) {
    triggered <<- TRUE
    tryCatch(thread_poll(), error = conditionMessage)
}
delayedAssign("f", lazyLoadDBfetch(key, datafile, compressed, envhook),
              eval.env = fake, assign.env = fake)
lockEnvironment(fake, bindings = TRUE)
job <- background(fake$f)
answer <- wait(job)
stopifnot(triggered, grepl("threadPoll", answer), identical(fake$f, answer),
          thread_info(job)[["exclusive"]] == 1)

# Replacing a package or base binding does not confer loader privileges.
ns <- asNamespace("nativecompat")
triggered <- FALSE
unlockBinding("cold_export", ns)
delayedAssign("cold_export", { triggered <<- TRUE; identity }, assign.env = ns)
lockBinding("cold_export", ns)
job <- background(nativecompat::cold_export(2L))
stopifnot(identical(wait(job), 2L), triggered, thread_info(job)[["exclusive"]] == 1)

triggered <- FALSE
unlockBinding("abbreviate", baseenv())
delayedAssign("abbreviate", { triggered <<- TRUE; identity }, assign.env = baseenv())
lockBinding("abbreviate", baseenv())
job <- background(base::abbreviate("x"))
stopifnot(identical(wait(job), "x"), triggered, thread_info(job)[["exclusive"]] == 1)

cat("Lazy package exports, private dependencies and user promises passed\n")
