# Also keep all 200 namespaces resident and enumerate every public registration
# in their own libs/*.so files. Function addresses vary across processes.
destination <- commandArgs(TRUE)[[1L]]
manifest <- read.csv("/study/packages.csv")
packages <- manifest$package[!is.na(manifest$rank)]
setwd(tempdir())
Sys.setenv(HOME = getwd(), BIOCONDUCTOR_ONLINE_VERSION_DIAGNOSIS = "FALSE",
           R_BIOC_VERSION = "3.24")
for (pkg in packages)
    loadNamespace(pkg)
stopifnot(all(packages %in% loadedNamespaces()))
library.dynam("askpass", "askpass", "/work/library")
library.dynam("client", "processx", "/work/library")

expected <- unlist(lapply(file.path("/work/library", packages, "libs"),
                          list.files, pattern = "[.]so$", full.names = TRUE))
dlls <- getLoadedDLLs()
paths <- vapply(dlls, function(d) d[["path"]], "")
stopifnot(all(expected %in% paths))
rows <- list()
for (path in expected) {
    routines <- getDLLRegisteredRoutines(dlls[[match(path, paths)]])
    for (kind in names(routines)) {
        entries <- routines[[kind]]
        if (length(entries)) {
            arity <- vapply(entries, function(r) r[["numParameters"]], 0L)
            rows[[length(rows) + 1L]] <- data.frame(
                dll = basename(path), interface = kind, routine = names(arity),
                arity = unname(arity))
        }
    }
}
registry <- do.call(rbind, rows)
print(table(registry$interface))
write.csv(registry, destination, row.names = FALSE)
