/* Loaded only by the untimed, instrumented R process. */
#include <Rinternals.h>
extern int rc_record;
extern unsigned long rc_counts[2][4];

SEXP refcount_start(void)
{
    for (int i = 0; i < 2; i++)
        for (int j = 0; j < 4; j++)
            __atomic_store_n(&rc_counts[i][j], 0, __ATOMIC_RELAXED);
    __atomic_store_n(&rc_record, 1, __ATOMIC_RELEASE);
    return R_NilValue;
}

SEXP refcount_end(void)
{
    __atomic_store_n(&rc_record, 0, __ATOMIC_RELEASE);
    SEXP result = PROTECT(allocVector(REALSXP, 8));
    for (int i = 0; i < 2; i++)
        for (int j = 0; j < 4; j++)
            REAL(result)[4*i + j] = __atomic_load_n(&rc_counts[i][j], __ATOMIC_RELAXED);
    UNPROTECT(1);
    return result;
}
