/* Build once with the pristine public headers. R_HOME and LD_LIBRARY_PATH
   select the same build for both the interpreter and the library tree. */
#define _POSIX_C_SOURCE 200809L
#define R_NO_REMAP
#include <Rembedded.h>
#include <Rinterface.h>
#include <Rinternals.h>
#include <R_ext/Parse.h>
#include <assert.h>
#include <stdint.h>
#include <inttypes.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static int64_t now(void)
{
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) abort();
    return INT64_C(1000000000) * t.tv_sec + t.tv_nsec;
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

static int64_t continuous(SEXP call, SEXP expected, int n, int keep)
{
    SEXP results = PROTECT(keep ? Rf_allocVector(VECSXP, n) : R_NilValue);
    SEXP answer;
    PROTECT_INDEX index;
    PROTECT_WITH_INDEX(answer = R_NilValue, &index);
    run("gc(full = TRUE)");

    int64_t start = now();
    for (int j = 0; j < n; j++) {
        /* Keep the last answer alive until the next one has been evaluated.
           Each new answer is rooted before storing it in the list. */
        REPROTECT(answer = Rf_eval(call, R_GlobalEnv), index);
        if (keep) SET_VECTOR_ELT(results, j, answer);
    }
    int64_t elapsed = now() - start;

    if (keep) {
        for (int j = 0; j < n; j++)
            assert(R_compute_identical(VECTOR_ELT(results, j), expected, 0));
    } else {
        assert(R_compute_identical(answer, expected, 0));
    }
    UNPROTECT(2);
    return elapsed;
}

static void sample(const char *phase, int i, int n, int width,
                   SEXP call, SEXP expected, SEXP check, SEXP idle)
{
    int keep = !strcmp(phase, "keep");
    int sustained = keep || !strcmp(phase, "drop");
    int warm = !sustained && strcmp(phase, "first") != 0;
    char setup[256];
    snprintf(setup, sizeof setup,
             "{set.seed(47L); runif(%dL); target <- .Random.seed; set.seed(47L)}",
             width ? 6 * (warm + n) : 0);
    run(setup);
    if (warm) {
        SEXP result = PROTECT(Rf_eval(call, R_GlobalEnv));
        assert(R_compute_identical(result, expected, 0));
        UNPROTECT(1);
    }
    if (!strcmp(phase, "idle")) Rf_eval(idle, R_GlobalEnv);

    int64_t start, elapsed;
    if (sustained) {
        elapsed = continuous(call, expected, n, keep);
    } else if (n == 1) {
        start = now();
        SEXP result = PROTECT(Rf_eval(call, R_GlobalEnv));
        elapsed = now() - start;
        assert(R_compute_identical(result, expected, 0));
        UNPROTECT(1);
    } else {
        /* Retain each answer for validation after the burst. */
        SEXP results[40];
        assert(n == 40);
        start = now();
        for (int j = 0; j < n; j++)
            results[j] = PROTECT(Rf_eval(call, R_GlobalEnv));
        elapsed = now() - start;
        for (int j = 0; j < n; j++)
            assert(R_compute_identical(results[j], expected, 0));
        UNPROTECT(n);
    }
    Rf_eval(check, R_GlobalEnv);
    printf("%s,%d,%d,%" PRId64 "\n", phase, i, n, elapsed);
}

int main(int argc, char **argv)
{
    assert(argc == 4);
    int width = atoi(argv[1]);
    int stock = !strcmp(argv[2], "stock");
    int smoke = !strcmp(argv[3], "smoke");
    assert(!stock || width == 0);
    char *args[] = {"literal", "--vanilla", "--slave", "--no-readline"};
    Rf_initEmbeddedR(4, args);
    R_Interactive = FALSE;
    char setup[256];
    snprintf(setup, sizeof setup,
             "{options(threads=%dL, warn=2L); compiler::enableJIT(0L); gc.time(TRUE);"
             " stopifnot(!interactive(), R.home() == Sys.getenv('R_HOME'))}", width ? width : 1);
    run(setup);
    SEXP call = PROTECT(parse(width ? "mtlapply(1:2, identity)" : "lapply(1:2, identity)"));
    SEXP reference = PROTECT(parse("list(1L, 2L)"));
    SEXP expected = PROTECT(Rf_eval(reference, R_GlobalEnv));
    SEXP check = PROTECT(parse(stock ?
        "stopifnot(identical(.Random.seed, target))" :
        "stopifnot(identical(.Random.seed, target), thread_info()$pending == 0L)"));
    SEXP idle = PROTECT(parse("Sys.sleep(0.1)"));
    for (int i = 1; i <= 101; i++) {
        int64_t start = now();
        int64_t elapsed = now() - start;
        printf("clock,%d,1,%" PRId64 "\n", i, elapsed);
    }
    sample("first", 1, 1, width, call, expected, check, idle);
    for (int i = 1; i <= (smoke ? 1 : 5); i++)
        sample("idle", i, 1, width, call, expected, check, idle);
    for (int i = 1; i <= (smoke ? 3 : 21); i++)
        sample("warm", i, 1, width, call, expected, check, idle);
    for (int i = 1; i <= (smoke ? 1 : 7); i++)
        sample("burst", i, 40, width, call, expected, check, idle);
    int n = smoke ? 256 : 50000;
    sample("drop", 1, n, width, call, expected, check, idle);
    sample("keep", 1, n, width, call, expected, check, idle);
    UNPROTECT(5);
    Rf_endEmbeddedR(0);
    return 0;
}
