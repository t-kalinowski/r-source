# Run both R and Rscript with GLIBC_TUNABLES unset. The loader must have
# room for all eight interpreters without exporting settings to child programs.
stopifnot(is.na(Sys.getenv("GLIBC_TUNABLES", unset = NA_character_)))
options(threads = 8L)
jobs <- lapply(1:8, function(i) background(repeat {}, shared = FALSE))
while (any(vapply(jobs, thread_status, "") == "queued")) {}
stopifnot(thread_info()$workers == 8L,
          all(vapply(jobs, thread_status, "") == "running"),
          identical(sort(vapply(jobs, function(f) thread_info(f)[["worker"]], 0)),
                    as.double(1:8)),
          all(vapply(jobs, cancel, FALSE)))
for (job in jobs) stopifnot(inherits(try(wait(job), silent = TRUE), "try-error"))
stopifnot(identical(mtlapply(1:8, function(i) i + 1L), as.list(2:9)))
cat("Eight native workers available without process environment overrides\n")
