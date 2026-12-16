options(threads.direct = TRUE, threads = 3L, warn = 2)

# Load the namespace, then use its exports on the worker before computing
# the serial reference. The package itself has not been modified.
packages <- c("xfun", "assertthat", "magrittr", "RColorBrewer")
invisible(lapply(packages, loadNamespace))
use <- function(x) {
    list(os = xfun::is_windows(),
         number = assertthat::is.number(x),
         flag = assertthat::is.flag(TRUE),
         value = magrittr::multiply_by(x, 3),
         maximum = RColorBrewer::brewer.pal.info$maxcolors)
}
first <- wait(background(use, 1L))
reference <- lapply(1:12, use)
stopifnot(identical(first, reference[[1L]]))
for (f in list(use, compiler::cmpfun(use)))
    stopifnot(identical(wait(background(f, 1L)), reference[[1L]]),
              identical(mtlapply(1:12, f), reference))
for (pkg in packages)
    stopifnot(isTRUE(wait(background(isNamespaceLoaded, pkg))))
stopifnot(identical(wait(background(loadedNamespaces())), loadedNamespaces()),
          identical(wait(background(environment(assertthat::is.number))),
                    asNamespace("assertthat")),
          thread_info()$snapshot_workers == 0L)
cat("Shared CRAN namespaces, closures, primitives and data passed\n")
