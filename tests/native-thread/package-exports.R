# Use the same installed R code as the serial interpreter. Capturing
# qualified calls must not load the packages or their DLLs in the workers.
options(threads = 2L, threads.direct = FALSE, warn = 2)
use <- function(x) {
    list(os = xfun::is_windows(),
         number = assertthat::is.number(x),
         flag = assertthat::is.flag(TRUE),
         value = magrittr::multiply_by(x, 3),
         maximum = RColorBrewer::brewer.pal.info$maxcolors)
}
reference <- lapply(1:12, use)
stopifnot(identical(wait(background(use(1L))), reference[[1L]]),
          identical(mtlapply(1:12, use), reference))
compiled <- compiler::cmpfun(use)
stopifnot(identical(mtlapply(1:12, compiled), reference))
for (pkg in c("xfun", "assertthat", "magrittr", "RColorBrewer")) {
    stopifnot(pkg %in% loadedNamespaces(),
              identical(wait(background(isNamespaceLoaded(pkg))), FALSE))
}
cat("Unmodified CRAN package exports in isolated workers passed\n")
