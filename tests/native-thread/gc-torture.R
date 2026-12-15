# Bounded protection/lifetime test. Run under a process timeout, e.g. 60 s.
options(threads = 1L)
stopifnot(identical(wait(background(1L)), 1L))
input <- numeric(5000)
input[] <- seq_along(input)
compiled <- compiler::cmpfun(function(x) {
    y <- x
    for (i in seq_len(3)) {
        y <- y + i
        gc()
    }
    list(y = y, original = x)
})
expected <- list(y = input + 6, original = input)

run_main_torture <- function() {
    old <- gctorture2(10)
    on.exit(gctorture2(old))
    for (i in seq_len(3)) {
        pending <- background(compiled(input))
        result <- wait(pending)
        stopifnot(identical(result, expected))
        rm(pending, result)
        gc()
    }
}
run_main_torture()
cat("PASS: main gctorture2(10), three captures/waits, compiled closure and lease graphs\n")

# Leave torture enabled through result capture. The next job must start
# with the ordinary worker settings.
pending <- background({
    gctorture2(10)
    compiled(input)
})
result <- wait(pending)
stopifnot(identical(result, expected))
stopifnot(identical(wait(background(gctorture2(0))), 0L))
rm(pending, result)
gc()
cat("PASS: worker gctorture2(10), compiled evaluation and result capture\n")
cat("All bounded GC torture checks passed.\n")
