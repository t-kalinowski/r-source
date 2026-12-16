options(threads.direct = TRUE, threads = 3L, warn = 2)

# Force the exports in the session. The direct path should see the same
# package namespaces, functions and data, including inside a compiled map.
use <- function(x) {
    list(os = xfun::is_windows(),
         number = assertthat::is.number(x),
         flag = assertthat::is.flag(TRUE),
         value = magrittr::multiply_by(x, 3),
         maximum = RColorBrewer::brewer.pal.info$maxcolors)
}
reference <- lapply(1:12, use)
for (f in list(use, compiler::cmpfun(use)))
    stopifnot(identical(wait(background(f, 1L)), reference[[1L]]),
              identical(mtlapply(1:12, f), reference))
for (pkg in c("xfun", "assertthat", "magrittr", "RColorBrewer"))
    stopifnot(isTRUE(wait(background(isNamespaceLoaded, pkg))))
stopifnot(identical(wait(background(loadedNamespaces())), loadedNamespaces()),
          identical(wait(background(environment(assertthat::is.number))),
                    asNamespace("assertthat")),
          thread_info()$snapshot_workers == 0L)
cat("Shared CRAN namespaces, closures, primitives and data passed\n")
