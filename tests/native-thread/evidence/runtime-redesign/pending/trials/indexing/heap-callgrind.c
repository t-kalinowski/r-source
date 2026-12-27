#include <Rinternals.h>
#include <valgrind/callgrind.h>

SEXP start_profile(void)
{
    CALLGRIND_START_INSTRUMENTATION;
    CALLGRIND_ZERO_STATS;
    return R_NilValue;
}

SEXP stop_profile(void)
{
    CALLGRIND_STOP_INSTRUMENTATION;
    return R_NilValue;
}
