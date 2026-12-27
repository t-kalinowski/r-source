#define R_NO_REMAP
#include <Rinternals.h>
#include <R_ext/Rdynload.h>
#include <R_ext/Visibility.h>
#include <time.h>

static double now(void)
{
    struct timespec t;
    if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)) Rf_error("clock_gettime failed");
    return 1e9 * t.tv_sec + t.tv_nsec;
}

static double read_list(SEXP x, int n)
{
    SEXP first = VECTOR_ELT(x, 0);
    int matches = 0;
    double start = now();
    for (int i = 0; i < n; ++i) matches += VECTOR_ELT(x, i & 1) == first;
    double cpu = now() - start;
    if (matches != n / 2) Rf_error("incorrect list reads");
    return cpu;
}

static SEXP measure(SEXP count, SEXP input)
{
    int n = Rf_asInteger(count);
    SEXP out = PROTECT(Rf_allocVector(REALSXP, 6));
    SEXP ints = PROTECT(Rf_allocVector(INTSXP, 2));
    SET_INTEGER_ELT(ints, 0, 0);
    SET_INTEGER_ELT(ints, 1, 1);
    SEXP list = PROTECT(Rf_allocVector(VECSXP, 2));
    SEXP a = PROTECT(Rf_ScalarInteger(1));
    SEXP b = PROTECT(Rf_ScalarInteger(2));
    SET_VECTOR_ELT(list, 0, a);
    SET_VECTOR_ELT(list, 1, b);
    SEXP dst = PROTECT(Rf_allocVector(VECSXP, 1));

    double *cpu = REAL(out);
    int sum = 0;
    double start = now();
    for (int i = 0; i < n; ++i) sum += INTEGER_ELT(ints, i & 1);
    cpu[0] = now() - start;
    if (sum != n / 2) Rf_error("incorrect integer reads");
    cpu[1] = read_list(list, n);
    cpu[2] = read_list(input, n);

    start = now();
    for (int i = 0; i < n; ++i) SET_INTEGER_ELT(ints, 0, i);
    cpu[3] = now() - start;
    if (INTEGER_ELT(ints, 0) != n - 1) Rf_error("incorrect integer write");

    start = now();
    for (int i = 0; i < n; ++i) SET_VECTOR_ELT(dst, 0, i & 1 ? b : a);
    cpu[4] = now() - start;
    if (VECTOR_ELT(dst, 0) != b) Rf_error("incorrect list write");

    /* Each object dies before the next allocation. Stay below worker GC. */
    SEXP last = R_NilValue;
    start = now();
    for (int i = 0; i < 4096; ++i) last = Rf_allocVector(INTSXP, 2);
    cpu[5] = now() - start;
    PROTECT(last);
    if (TYPEOF(last) != INTSXP || XLENGTH(last) != 2) Rf_error("incorrect allocation");
    UNPROTECT(7);
    return out;
}

const R_CallMethodDef attribute_visible R_ThreadSharedMethods_v1[] = {
    {"measure", (DL_FUNC) &measure, 2},
    {NULL, NULL, 0}
};

void attribute_visible R_init_ownership(DllInfo *dll)
{
    R_registerRoutines(dll, NULL, R_ThreadSharedMethods_v1, NULL, NULL);
    R_useDynamicSymbols(dll, FALSE);
    R_forceSymbols(dll, TRUE);
}
