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
problem <- tryCatch(wait(background(conditionMessage, errorCondition("test"))),
                    error = identity)
unlockBinding("conditionMessage.condition", baseenv())
assign("conditionMessage.condition", original, envir = baseenv())
lockBinding("conditionMessage.condition", baseenv())
stopifnot(inherits(problem, "thread_error"), !triggered,
          grepl("cannot force shared promise", problem$message))

# A user promise does not become trusted just because it spells the
# loader's name, or because its environment and binding are locked.
fake <- new.env()
fake$lazyLoadDBfetch <- function(...) { triggered <<- TRUE; 42L }
delayedAssign("f", lazyLoadDBfetch(key, datafile, compressed, envhook),
              eval.env = fake, assign.env = fake)
lockEnvironment(fake, bindings = TRUE)
problem <- tryCatch(wait(background(fake$f)), error = identity)
stopifnot(inherits(problem, "thread_error"),
          grepl("cannot force shared promise", conditionMessage(problem)),
          !triggered, identical(fake$f, 42L), triggered)

# A delayed replacement of a package binding is a user expression too.
ns <- asNamespace("nativecompat")
triggered <- FALSE
unlockBinding("cold_export", ns)
delayedAssign("cold_export", { triggered <<- TRUE; identity }, assign.env = ns)
lockBinding("cold_export", ns)
problem <- tryCatch(wait(background(nativecompat::cold_export(2L))), error = identity)
stopifnot(inherits(problem, "thread_error"), !triggered,
          grepl("cannot force shared promise", conditionMessage(problem)))

# The same rule applies to base. The original loader's privilege must
# not transfer with a name when the caller replaces its binding.
unlockBinding("abbreviate", baseenv())
delayedAssign("abbreviate", { triggered <<- TRUE; identity }, assign.env = baseenv())
lockBinding("abbreviate", baseenv())
problem <- tryCatch(wait(background(base::abbreviate("x"))), error = identity)
stopifnot(inherits(problem, "thread_error"), !triggered,
          grepl("cannot force shared promise", conditionMessage(problem)))

cat("Lazy package exports, private dependencies and untrusted promises passed\n")
