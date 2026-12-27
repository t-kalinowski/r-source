/* The two R calls and any intervening expression run on the session thread. */
#define _POSIX_C_SOURCE 200809L
#define R_NO_REMAP
#include <Rinternals.h>
#include <stdint.h>
#include <time.h>

static int64_t ns(clockid_t clock)
{
    struct timespec t;
    if (clock_gettime(clock, &t)) Rf_error("clock_gettime failed");
    return INT64_C(1000000000) * t.tv_sec + t.tv_nsec;
}

typedef struct { int64_t cpu, wall, session; } Stamp;

static Stamp stamp(void)
{
    Stamp t;
    t.cpu = ns(CLOCK_PROCESS_CPUTIME_ID);
    t.wall = ns(CLOCK_MONOTONIC);
    t.session = ns(CLOCK_THREAD_CPUTIME_ID);
    return t;
}

static Stamp quiet(void)
{
    const struct timespec q = { .tv_nsec = 5000000 };
    if (nanosleep(&q, NULL)) Rf_error("nanosleep failed");
    return stamp();
}

SEXP probe(SEXP op, SEXP gap, SEXP expected, SEXP env)
{
    Stamp begin = stamp();
    SEXP a = PROTECT(Rf_eval(op, env));
    int64_t returned = ns(CLOCK_MONOTONIC);
    if (gap != R_NilValue) Rf_eval(gap, env);
    int64_t submitted = ns(CLOCK_MONOTONIC);
    SEXP b = PROTECT(Rf_eval(op, env));
    int64_t finished = ns(CLOCK_MONOTONIC);
    Stamp last = stamp();
    Stamp first = quiet();
    Stamp second = quiet();

    if (!R_compute_identical(a, expected, 0) || !R_compute_identical(b, expected, 0))
        Rf_error("map result differs from lapply");
    int64_t dt[] = { submitted - returned, finished - submitted,
                     first.cpu - last.cpu, second.cpu - first.cpu,
                     first.session - last.session, second.session - first.session,
                     first.wall - last.wall, second.wall - first.wall,
                     second.cpu - begin.cpu };
    int count = sizeof(dt) / sizeof(dt[0]);
    SEXP out = PROTECT(Rf_allocVector(REALSXP, count));
    for (int i = 0; i < count; ++i) REAL(out)[i] = dt[i] / 1000.;
    UNPROTECT(3);
    return out;
}
