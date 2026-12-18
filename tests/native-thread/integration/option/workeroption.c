#define R_NO_REMAP
#include <R.h>
#include <Rinternals.h>
#include <R_ext/Rdynload.h>
#include <R_ext/Visibility.h>

static SEXP read_option(SEXP tag)
{
    if (TYPEOF(tag) != SYMSXP) Rf_error("expected an option name");
    return Rf_GetOption1(tag);
}

/* This example has only one method. Keep any unreviewed methods
   exclusively in the ordinary registration table. */
const R_CallMethodDef attribute_visible R_ThreadSharedMethods_v1[] = {
    {"read_option", (DL_FUNC) &read_option, 1},
    {NULL, NULL, 0}
};

void attribute_visible R_init_workeroption(DllInfo *dll)
{
    R_registerRoutines(dll, NULL, R_ThreadSharedMethods_v1, NULL, NULL);
    R_useDynamicSymbols(dll, FALSE);
    R_forceSymbols(dll, TRUE);
}
