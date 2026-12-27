/* Compile once using stock R's public headers. Run in a fresh process
   for each build and width. All evaluation occurs on the session thread. */
#define _POSIX_C_SOURCE 200809L
#define R_NO_REMAP
#include <Rembedded.h>
#include <Rinterface.h>
#include <Rinternals.h>
#include <R_ext/Parse.h>
#include <assert.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

typedef struct {
    int64_t cpu, wall, session;
} Stamp;

static int64_t ns(clockid_t id)
{
    struct timespec t;
    if (clock_gettime(id, &t)) abort();
    return INT64_C(1000000000) * t.tv_sec + t.tv_nsec;
}

/* At the end of the burst, read total CPU as soon as the last
   evaluation returns. Keep the order the same at all boundaries. */
static Stamp stamp(void)
{
    Stamp s;
    s.cpu = ns(CLOCK_PROCESS_CPUTIME_ID);
    s.wall = ns(CLOCK_MONOTONIC);
    s.session = ns(CLOCK_THREAD_CPUTIME_ID);
    return s;
}

static Stamp quiet(long milliseconds)
{
    const struct timespec pause = { .tv_nsec = milliseconds * 1000000L };
    if (nanosleep(&pause, NULL)) abort();
    return stamp();
}

static SEXP parse(const char *source)
{
    ParseStatus status;
    SEXP text = PROTECT(Rf_mkString(source));
    SEXP exprs = PROTECT(R_ParseVector(text, -1, &status, R_NilValue));
    assert(status == PARSE_OK && Rf_length(exprs) == 1);
    SEXP expr = VECTOR_ELT(exprs, 0);
    UNPROTECT(2);
    return expr;
}

static void run(const char *source)
{
    SEXP expr = PROTECT(parse(source));
    Rf_eval(expr, R_GlobalEnv);
    UNPROTECT(1);
}

static void interval(Stamp start, Stamp end)
{
    printf(",%" PRId64 ",%" PRId64 ",%" PRId64,
           end.wall - start.wall, end.cpu - start.cpu,
           end.session - start.session);
}

enum { BURST = 40 };

static void workload(const char *name, const char *source, const char *reference,
                     int samples, SEXP setup, SEXP check)
{
    SEXP call = PROTECT(parse(source));
    SEXP expr = PROTECT(parse(reference));
    SEXP expected = PROTECT(Rf_eval(expr, R_GlobalEnv));
    for (int i = 1; i <= samples; ++i) {
        Rf_eval(setup, R_GlobalEnv);
        SEXP warm = PROTECT(Rf_eval(call, R_GlobalEnv));
        SEXP results[BURST];
        /* Keep the warmup's trailing CPU charges out of the burst.
           The first of the 40 calls includes waking the workers. */
        Stamp start = quiet(5);
        for (int j = 0; j < BURST; ++j)
            results[j] = PROTECT(Rf_eval(call, R_GlobalEnv));
        Stamp end = stamp();
        Stamp first = quiet(50);
        Stamp second = quiet(50);
        SEXP next = PROTECT(Rf_eval(call, R_GlobalEnv));
        Stamp finish = stamp();

        assert(R_compute_identical(warm, expected, 0));
        for (int j = 0; j < BURST; ++j)
            assert(R_compute_identical(results[j], expected, 0));
        assert(R_compute_identical(next, expected, 0));
        Rf_eval(check, R_GlobalEnv);
        UNPROTECT(BURST + 2);

        printf("%s,%d", name, i);
        interval(start, end);
        interval(end, first);
        interval(first, second);
        interval(second, finish);
        putchar('\n');
    }
    UNPROTECT(3);
}

int main(int argc, char **argv)
{
    assert(argc == 3);
    int width = atoi(argv[1]);
    int samples = atoi(argv[2]);
    assert((width == 0 || width == 2 || width == 5) && samples > 0);
    char *args[] = {"idle", "--vanilla", "--slave", "--no-readline"};
    Rf_initEmbeddedR(4, args);
    R_Interactive = FALSE;
    char buffer[256];
    snprintf(buffer, sizeof buffer,
             "{options(threads=%dL, warn=2L); compiler::enableJIT(0L);"
             " stopifnot(!interactive(), R.home() == Sys.getenv('R_HOME'));"
             " inc <- compiler::cmpfun(function(i) i + 1L)}",
             width ? width : 1);
    run(buffer);
    snprintf(buffer, sizeof buffer,
             "{set.seed(47L); runif(%dL); target <- .Random.seed; set.seed(47L)}",
             width ? 6 * (BURST + 2) : 0);
    SEXP setup = PROTECT(parse(buffer));
    SEXP check = PROTECT(parse(width ?
        "stopifnot(identical(.Random.seed, target), thread_info()$pending == 0L)" :
        "stopifnot(identical(.Random.seed, target))"));
    workload("identity", width ? "mtlapply(1:2, identity)" : "lapply(1:2, identity)",
             "list(1L, 2L)", samples, setup, check);
    workload("increment", width ? "mtlapply(1:200, inc)" : "lapply(1:200, inc)",
             "as.list(2:201)", samples, setup, check);
    workload("future", width ? "list(wait(background(identity, 1L)))" : "lapply(1L, identity)",
             "list(1L)", samples, setup, check);
    UNPROTECT(2);
    Rf_endEmbeddedR(0);
    return 0;
}
