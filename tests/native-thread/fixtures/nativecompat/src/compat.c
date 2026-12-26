#define R_NO_REMAP
#define ENABLE_LEGACY_NONAPI_FUNS /* exercise the exported DATAPTR too */
#include <R.h>
#include <Rinternals.h>
#include <R_ext/Rdynload.h>
#include <R_ext/Utils.h>
#include <R_ext/Visibility.h>
#include <pthread.h>

static SEXP native_hold(SEXP x, SEXP f) {
    const double *p = REAL_RO(x);
    SEXP call = PROTECT(Rf_lang1(f));
    Rf_eval(call, R_GlobalEnv);
    UNPROTECT(1);
    return Rf_ScalarReal(p[0]);
}

static SEXP native_make(SEXP size) {
    int n = Rf_asInteger(size);
    if (n < 0 || n == NA_INTEGER) Rf_error("invalid size");
    SEXP out = PROTECT(Rf_allocVector(VECSXP, n));
    for (int i = 0; i < n; ++i) {
        SEXP child = PROTECT(Rf_allocVector(REALSXP, 32));
        for (int j = 0; j < 32; ++j) REAL(child)[j] = i + j;
        SET_VECTOR_ELT(out, i, child);
        UNPROTECT(1);
    }
    UNPROTECT(1);
    return out;
}
static SEXP native_apply(SEXP f, SEXP x) {
    SEXP call = PROTECT(Rf_lang2(f, x));
    SEXP out = Rf_eval(call, R_GlobalEnv);
    UNPROTECT(1);
    return out;
}
static SEXP native_protect(SEXP count, SEXP f) {
    pthread_t owner = pthread_self();
    int n = Rf_asInteger(count);
    SEXP call = PROTECT(Rf_lang1(f));
    SEXP token = PROTECT(Rf_ScalarInteger(n));
    for (int i = 0; i < n; ++i) PROTECT(R_NilValue);
    SEXP result = Rf_eval(call, R_GlobalEnv);
    if (!pthread_equal(owner, pthread_self())) Rf_error("callback changed worker");
    if (TYPEOF(token) != INTSXP || INTEGER(token)[0] != n)
        Rf_error("lost a protected value during the callback");
    UNPROTECT(n + 2);
    return result;
}
/* Consume C stack without adding R expressions or protection entries.
   Reading the local array after recursion keeps the frame live. */
static int recurse(int n) {
    if (n <= 0) return 0;
    volatile char frame[4096];
    int i = n % sizeof(frame);
    frame[i] = 1;
    R_CheckStack();
    return recurse(n - 1) + frame[i];
}
static SEXP native_recurse(SEXP n) {
    return Rf_ScalarInteger(recurse(Rf_asInteger(n)));
}
static SEXP native_checkpoint(SEXP before, SEXP after) {
    SEXP first = PROTECT(Rf_lang1(before));
    SEXP second = PROTECT(Rf_lang1(after));
    Rf_eval(first, R_GlobalEnv);
    R_CheckUserInterrupt();
    SEXP result = Rf_eval(second, R_GlobalEnv);
    UNPROTECT(2);
    return result;
}
static SEXP external_checkpoint(SEXP args) {
    return native_checkpoint(CADR(args), CADDR(args));
}
static SEXP native_context(SEXP env) {
    return Rf_ScalarLogical(R_GetCurrentEnv() == env);
}
static SEXP native_error(void) {
    Rf_error("native expected condition");
    return R_NilValue;
}
static SEXP native_condition(SEXP call, SEXP kind) {
    switch (Rf_asInteger(kind)) {
    case 1: Rf_warning("numeric argument %d", 1); break;
    case 2: Rf_warningcall(call, "numeric argument %d\n", 2); break;
    case 3: Rf_warningcall_immediate(call, "numeric argument %d", 3); break;
    case 5: Rprintf("native output\n"); break;
    case 6: REprintf("native diagnostic\n"); break;
    default: Rf_errorcall(call, "numeric argument %d", 4);
    }
    return call;
}
static SEXP native_pointer(void) {
    return R_MakeExternalPtr(NULL, R_NilValue, R_NilValue);
}
typedef struct {
    SEXP function;
    SEXP argument;
} trycatch_args;
static SEXP trycatch_body(void *data) {
    trycatch_args *args = data;
    SEXP call = PROTECT(Rf_lang2(args->function, args->argument));
    SEXP value = Rf_eval(call, R_GlobalEnv);
    UNPROTECT(1);
    return value;
}
static SEXP trycatch_handler(SEXP condition, void *data) {
    return Rf_mkString("caught");
}
static SEXP native_trycatch(SEXP function, SEXP argument) {
    trycatch_args args = {function, argument};
    return R_tryCatchError(trycatch_body, &args, trycatch_handler, NULL);
}
static SEXP calling_failure(void *data) {
    Rf_error("calling handler test");
    return R_NilValue;
}
static SEXP calling_probe(SEXP condition, void *data) {
    *(int *) data = 1;
    return R_NilValue;
}
static SEXP calling_body(void *data) {
    return R_withCallingErrorHandler(calling_failure, NULL,
                                     calling_probe, data);
}
static SEXP calling_catch(SEXP condition, void *data) {
    return Rf_ScalarLogical(*(int *) data);
}
static SEXP native_calling_handler(void) {
    int seen = 0;
    return R_tryCatchError(calling_body, &seen, calling_catch, &seen);
}
static SEXP native_tryeval(SEXP expr, SEXP env, SEXP silent) {
    int error;
    SEXP value = Rf_asLogical(silent) ?
        R_tryEvalSilent(expr, env, &error) : R_tryEval(expr, env, &error);
    return error ? R_NilValue : value;
}
static int initialized = 0;
static SEXP native_identity(SEXP x) { return x; }

static SEXP native_option(SEXP tag) {
    if (TYPEOF(tag) != SYMSXP) Rf_error("expected an option name");
    return Rf_GetOption1(tag);
}

static SEXP native_read(SEXP env, SEXP key, SEXP missing) {
    return R_getVarEx(key, env, TRUE, missing);
}

static SEXP native_bind(SEXP env, SEXP key, SEXP value, SEXP inherit) {
    Rboolean search = Rf_asLogical(inherit);
    if (search) Rf_setVar(key, value, env);
    else Rf_defineVar(key, value, env);
    return R_getVar(key, env, search);
}

static SEXP native_remove(SEXP env, SEXP key) {
    if (!R_existsVarInFrame(env, key)) return Rf_ScalarLogical(FALSE);
    R_removeVarFromFrame(key, env);
    return Rf_ScalarLogical(TRUE);
}

static SEXP native_nargs(SEXP args) {
    return Rf_ScalarInteger(Rf_length(CDR(args)));
}
static SEXP native_frame(SEXP call, SEXP op, SEXP args, SEXP env) {
    return env;
}
static SEXP native_language(SEXP x, SEXP action) {
    switch (Rf_asInteger(action)) {
    case 1: SET_TAG(x, TAG(x)); return x;
    case 2: SETCAR(x, CAR(x)); return x;
    case 3: SETCDR(x, CDR(x)); return x;
    case 4: SETCADR(x, CADR(x)); return x;
    case 5: SETCADDR(x, CADDR(x)); return x;
    case 6: SETCADDDR(x, CADDDR(x)); return x;
    case 7: SETCAD4R(x, CAD4R(x)); return x;
    case 8: {
        /* The head belongs to us, but the destination cell does not. */
        SEXP prefix = PROTECT(Rf_cons(R_NilValue, x));
        SETCADR(prefix, CAR(x));
        UNPROTECT(1);
        return prefix;
    }
    }
    SEXP call = PROTECT(Rf_lang3(Rf_install("list"), x, R_NilValue));
    SET_TAG(CDR(call), Rf_install("first"));
    SETCADDR(call, x);
    SEXP tail = PROTECT(Rf_allocList(2));
    SETCAR(tail, x);
    SETCADR(tail, x);
    Rf_listAppend(call, tail);
    UNPROTECT(2);
    return call;
}
static SEXP native_writable(SEXP x) {
    return Rf_ScalarReal(REAL(x)[0]);
}
static SEXP native_modify(SEXP x, SEXP kind) {
    switch (Rf_asInteger(kind)) {
    case 1: return Rf_ScalarReal(INTEGER(x)[0]);
    case 2: return Rf_ScalarLogical(LOGICAL(x)[0]);
    case 3: return Rf_setAttrib(x, R_NamesSymbol, R_NilValue);
    case 4: SHALLOW_DUPLICATE_ATTRIB(x, x); break;
    case 5: (void) DATAPTR(x); break;
    case 6: SET_STRING_ELT(x, 0, STRING_ELT(x, 1)); break;
    case 7: (void) COMPLEX(x); break;
    case 8: (void) RAW(x); break;
    case 9: SET_INTEGER_ELT(x, 0, INTEGER_ELT(x, 1)); break;
    case 10: SET_LOGICAL_ELT(x, 0, LOGICAL_ELT(x, 1)); break;
    case 11: SET_REAL_ELT(x, 0, REAL_ELT(x, 1)); break;
    case 12: SET_COMPLEX_ELT(x, 0, COMPLEX_ELT(x, 1)); break;
    case 13: SET_RAW_ELT(x, 0, RAW_ELT(x, 1)); break;
    default: Rf_error("unknown vector operation");
    }
    return x;
}
static SEXP native_replace(SEXP x) {
    SET_VECTOR_ELT(x, 0, R_NilValue);
    return x;
}
static SEXP native_last(SEXP x) {
    R_xlen_t end = XLENGTH(x) - 1;
    const int *p = DATAPTR_OR_NULL(x);
    return Rf_ScalarInteger(p ? p[end] : INTEGER_ELT(x, end));
}
static SEXP native_spin(void) {
    for (;;) R_CheckUserInterrupt();
}
static SEXP native_worker(SEXP x) {
    const double *data = REAL_RO(x);
    double sum = 0;
    for (R_xlen_t i = 0; i < XLENGTH(x); i++) sum += data[i];
    SEXP result = PROTECT(Rf_allocVector(VECSXP, 2));
    SET_VECTOR_ELT(result, 0, Rf_ScalarLogical(initialized));
    SET_VECTOR_ELT(result, 1, Rf_ScalarReal(sum));
    UNPROTECT(1);
    return result;
}

/* Reentrant calls in the initialized session DLL. Stock R ignores this. */
const R_CallMethodDef attribute_visible R_ThreadSharedMethods_v1[] = {
    {"native_context", (DL_FUNC) &native_context, 1},
    {"native_apply", (DL_FUNC) &native_apply, 2},
    {"native_protect", (DL_FUNC) &native_protect, 2},
    {"native_recurse", (DL_FUNC) &native_recurse, 1},
    {"native_checkpoint", (DL_FUNC) &native_checkpoint, 2},
    {"native_option", (DL_FUNC) &native_option, 1},
    {"native_read", (DL_FUNC) &native_read, 3},
    {"native_bind", (DL_FUNC) &native_bind, 4},
    {"native_remove", (DL_FUNC) &native_remove, 2},
    {"native_language", (DL_FUNC) &native_language, 2},
    {"native_last", (DL_FUNC) &native_last, 1},
    {"native_identity", (DL_FUNC) &native_identity, 1},
    {"native_worker", (DL_FUNC) &native_worker, 1},
    {"native_condition", (DL_FUNC) &native_condition, 2},
    {"native_modify", (DL_FUNC) &native_modify, 2},
    {"native_error", (DL_FUNC) &native_error, 0},
    {"native_make", (DL_FUNC) &native_make, 1},
    {"native_writable", (DL_FUNC) &native_writable, 1},
    {"native_replace", (DL_FUNC) &native_replace, 1},
    {"native_spin", (DL_FUNC) &native_spin, 0},
    {NULL, NULL, 0}
};
static const R_CallMethodDef methods[] = {
    {"native_context", (DL_FUNC) &native_context, 1},
    {"native_option", (DL_FUNC) &native_option, 1},
    {"native_read", (DL_FUNC) &native_read, 3},
    {"native_bind", (DL_FUNC) &native_bind, 4},
    {"native_remove", (DL_FUNC) &native_remove, 2},
    {"native_language", (DL_FUNC) &native_language, 2},
    {"native_last", (DL_FUNC) &native_last, 1},
    {"native_identity", (DL_FUNC) &native_identity, 1},
    {"native_condition", (DL_FUNC) &native_condition, 2},
    {"native_modify", (DL_FUNC) &native_modify, 2},
    {"native_writable", (DL_FUNC) &native_writable, 1},
    {"native_replace", (DL_FUNC) &native_replace, 1},
    {"native_spin", (DL_FUNC) &native_spin, 0},
    {"native_hold", (DL_FUNC) &native_hold, 2},
    {"native_make", (DL_FUNC) &native_make, 1},
    {"native_worker", (DL_FUNC) &native_worker, 1},
    {"native_apply", (DL_FUNC) &native_apply, 2},
    {"native_protect", (DL_FUNC) &native_protect, 2},
    {"native_recurse", (DL_FUNC) &native_recurse, 1},
    {"native_checkpoint", (DL_FUNC) &native_checkpoint, 2},
    {"native_error", (DL_FUNC) &native_error, 0},
    {"native_pointer", (DL_FUNC) &native_pointer, 0},
    {"native_trycatch", (DL_FUNC) &native_trycatch, 2},
    {"native_calling_handler", (DL_FUNC) &native_calling_handler, 0},
    {"native_tryeval", (DL_FUNC) &native_tryeval, 3},
    {NULL, NULL, 0}
};
const R_ExternalMethodDef attribute_visible R_ThreadSharedExternalMethods_v1[] = {
    {"external_checkpoint", (DL_FUNC) &external_checkpoint, 2},
    {"native_nargs", (DL_FUNC) &native_nargs, -1},
    {NULL, NULL, 0}
};
const R_ExternalMethodDef attribute_visible R_ThreadSharedExternal2Methods_v1[] = {
    {"native_frame", (DL_FUNC) &native_frame, 0},
    {NULL, NULL, 0}
};
static const R_ExternalMethodDef external[] = {
    {"external_checkpoint", (DL_FUNC) &external_checkpoint, 2},
    {"native_nargs", (DL_FUNC) &native_nargs, -1},
    {"native_frame", (DL_FUNC) &native_frame, 0},
    {"native_unlisted", (DL_FUNC) &native_nargs, -1},
    {NULL, NULL, 0}
};
void attribute_visible R_init_nativecompat(DllInfo *dll) {
    initialized = 1;
    R_registerRoutines(dll, NULL, methods, NULL, external);
    R_useDynamicSymbols(dll, FALSE);
    R_forceSymbols(dll, TRUE);
}
