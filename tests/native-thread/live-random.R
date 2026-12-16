options(threads = 4L, threads.direct = TRUE, warn = 2)

weights <- (1:500) / 500
draw <- function(i, kind) {
    set.seed(i, kind)
    list(RNGkind(), sample(letters), sample.int(500L, 1200L, TRUE, weights),
         sample.int(10L, 8L, prob = weights[1:10]),
         sample.int(2e7, 20L), sample.int(2^36, 10L))
}
for (kind in c("Mersenne-Twister", "L'Ecuyer-CMRG")) {
    expected <- lapply(1:12, draw, kind = kind)
    set.seed(417L, "Mersenne-Twister")
    before <- .Random.seed
    stopifnot(identical(mtlapply(1:12, draw, kind = kind), expected),
              identical(before, .Random.seed), identical(weights, (1:500) / 500))

    jobs <- lapply(1:12, function(i) background(draw, i, kind))
    session <- sample.int(1000000L, 4000L)
    for (i in seq_along(jobs))
        stopifnot(identical(wait(jobs[[i]]), expected[[i]]))
    set.seed(417L)
    stopifnot(identical(session, sample.int(1000000L, 4000L)))
}

# A reused OS thread cannot retain a prior job's stream or generator.
options(threads = 1L)
before <- .Random.seed
first <- background({ set.seed(8L, "L'Ecuyer-CMRG"); sample.int(10L) })
invisible(wait(first))
stopifnot(identical(wait(background(RNGkind())), RNGkind()))
unseeded <- function(job) {
    err <- tryCatch(wait(job), error = identity)
    stopifnot(inherits(err, "thread_error"),
              grepl("set.seed", conditionMessage(err), fixed = TRUE))
}
unseeded(then(first, function(x) sample(x)))
unseeded(background(set.seed(NULL)))
unseeded(background(set.seed(10L, "user-supplied")))
unseeded(background(RNGkind("user-supplied")))
unseeded(background(.Random.seed))
unseeded(background({ set.seed(2L); get(".Random.seed", globalenv()) }))
local_seed <- local({ .Random.seed <- 91L; function() .Random.seed })
stopifnot(identical(wait(background(local_seed)), 91L))
failed <- background({ set.seed(2L); stop("discard") })
stopifnot(inherits(tryCatch(wait(failed), error = identity), "thread_error"))
unseeded(background(sample.int(10L)))
stopifnot(identical(before, .Random.seed), thread_info()$snapshot_workers == 0L)
