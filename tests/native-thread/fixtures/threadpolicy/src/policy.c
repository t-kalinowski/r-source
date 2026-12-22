#define R_NO_REMAP
#define R_INTERFACE_PTRS
#include <R.h>
#include <Rinternals.h>
#include <Rinterface.h>
#include <R_ext/Rdynload.h>
#include <R_ext/Visibility.h>
#include <R_ext/Altrep.h>
#include <R_ext/Rallocators.h>
#include <R_ext/Connections.h>
#include <R_ext/Random.h>
#include <R_ext/Parse.h>
#include <R_ext/Utils.h>
#include <stdlib.h>
#include <stdint.h>
#include <poll.h>
#include <pthread.h>

#if R_CONNECTIONS_VERSION != 1
# error "This fixture requires R connection ABI version 1"
#endif

/* Upstream exports this allocator entry point but deliberately does not
   declare it as supported public API in Rinternals.h.  Build this fixture
   against pristine R of the identical release, never the patched headers. */
extern SEXP Rf_allocVector3(SEXPTYPE, R_xlen_t, R_allocator_t *);

static int allocation_calls, allocation_frees, allocation_live;
static int connection_opens, connection_closes, connection_destroys;

static void *fixture_allocate(R_allocator_t *allocator, size_t size) {
    ++allocation_calls;
    int mode = (int) (intptr_t) allocator->data;
    if (mode == 1) return NULL;
    if (mode == 2) Rf_error("fixture allocator nonlocal failure");
    void *memory = malloc(size);
    if (memory) ++allocation_live;
    return memory;
}

static void fixture_free(R_allocator_t *allocator, void *memory) {
    (void) allocator;
    if (memory) {
        ++allocation_frees;
        --allocation_live;
        free(memory);
    }
}

static SEXP native_custom_vector(SEXP length, SEXP failure) {
    int size = Rf_asInteger(length), mode = Rf_asInteger(failure);
    if (size < 1024 || size == NA_INTEGER)
        Rf_error("fixture length must be at least 1024");
    if (mode < 0 || mode > 2 || mode == NA_INTEGER)
        Rf_error("invalid fixture failure mode");
    R_allocator_t allocator = {
        fixture_allocate, fixture_free, NULL, (void *) (intptr_t) mode
    };
    SEXP result = PROTECT(Rf_allocVector3(REALSXP, size, &allocator));
    for (int i = 0; i < size; i++) REAL(result)[i] = i + 1;
    UNPROTECT(1);
    return result;
}

static Rboolean fixture_connection_open(Rconnection con) {
    ++connection_opens;
    con->isopen = TRUE;
    return TRUE;
}

static void fixture_connection_close(Rconnection con) {
    ++connection_closes;
    con->isopen = FALSE;
}

static void fixture_connection_destroy(Rconnection con) {
    (void) con;
    ++connection_destroys;
}

static size_t fixture_connection_read(void *buffer, size_t size,
                                      size_t count, Rconnection con) {
    (void) buffer;
    (void) size;
    (void) count;
    (void) con;
    return 0;
}

static SEXP native_custom_connection(void) {
    Rconnection con;
    SEXP result = PROTECT(R_new_custom_connection(
        "threadpolicy empty input", "rb", "threadpolicy_connection", &con));
    con->open = fixture_connection_open;
    con->close = fixture_connection_close;
    con->destroy = fixture_connection_destroy;
    con->read = fixture_connection_read;
    con->canread = TRUE;
    con->canwrite = con->canseek = con->text = FALSE;
    fixture_connection_open(con);
    UNPROTECT(1);
    return result;
}

static SEXP native_custom_stats(void) {
    static const char * const names[] = {
        "allocation_calls", "allocation_frees", "allocation_live",
        "connection_opens", "connection_closes", "connection_destroys"
    };
    int values[] = {
        allocation_calls, allocation_frees, allocation_live,
        connection_opens, connection_closes, connection_destroys
    };
    SEXP result = PROTECT(Rf_allocVector(INTSXP, 6));
    SEXP labels = PROTECT(Rf_allocVector(STRSXP, 6));
    for (int i = 0; i < 6; i++) {
        INTEGER(result)[i] = values[i];
        SET_STRING_ELT(labels, i, Rf_mkChar(names[i]));
    }
    Rf_setAttrib(result, R_NamesSymbol, labels);
    UNPROTECT(2);
    return result;
}

/* Deliberately bypass copy-on-modify, as reference-oriented native code can. */
static SEXP native_mutate(SEXP x, SEXP value) {
    if (TYPEOF(x) != REALSXP || XLENGTH(x) == 0) Rf_error("expected nonempty double vector");
    const double *available = REAL_OR_NULL(x);
    const double *read = REAL_RO(x);
    double *write = REAL(x);
    if ((available && available != read) || read != write)
        Rf_error("read-only and writable data addresses differ");
    write[0] = Rf_asReal(value);
    return R_NilValue;
}
static SEXP native_replace_strings(SEXP x) {
    SEXP value = PROTECT(Rf_mkChar("replacement"));
    for (R_xlen_t i = 0; i < XLENGTH(x); i++)
        SET_STRING_ELT(x, i, value);
    UNPROTECT(1);
    return R_NilValue;
}
static SEXP native_clear_first(SEXP x) {
    SET_VECTOR_ELT(x, 0, R_NilValue);
    return R_NilValue;
}

/* Inspect children without creating another reference to each in R. */
static SEXP native_shared_elements(SEXP x) {
    R_xlen_t n = XLENGTH(x);
    SEXP flags = PROTECT(Rf_allocVector(LGLSXP, n));
    for (R_xlen_t i = 0; i < n; i++)
        LOGICAL(flags)[i] = MAYBE_SHARED(VECTOR_ELT(x, i));
    UNPROTECT(1);
    return flags;
}

static SEXP native_set_attribute(SEXP x, SEXP name, SEXP value) {
    return Rf_setAttrib(x, name, value);
}

static SEXP native_materialized(SEXP x) {
    return Rf_ScalarLogical(DATAPTR_OR_NULL(x) != NULL);
}

static SEXP native_callback(SEXP f) {
    SEXP call = PROTECT(Rf_lang1(f));
    SEXP out = Rf_eval(call, R_GlobalEnv);
    UNPROTECT(1);
    return out;
}

static SEXP native_parse(SEXP text) {
    ParseStatus status;
    SEXP value = R_ParseVector(text, -1, &status, R_NilValue);
    if (status != PARSE_OK) Rf_error("invalid syntax");
    return value;
}

/* This DLL has ordinary R registration only. Exercise the public API on
   the original caller's stack, including a collection inside a callback. */
static pthread_t initializing_thread;
static SEXP native_compute(SEXP caller, SEXP f, SEXP x) {
    if (pthread_equal(initializing_thread, pthread_self()))
        Rf_error("expected a worker");
    if (R_GetCurrentEnv() != caller)
        Rf_error("lost the calling frame");
    R_CheckStack();
    PROTECT_INDEX index;
    SEXP out;
    PROTECT_WITH_INDEX(out = Rf_allocVector(INTSXP, 1), &index);
    int *scratch = (int *) R_alloc(1, sizeof(int));
    *scratch = INTEGER(x)[0];
    SEXP value = PROTECT(native_callback(f));
    R_gc();
    REPROTECT(out = Rf_lengthgets(out, 2), index);
    INTEGER(out)[0] = *scratch;
    INTEGER(out)[1] = Rf_asInteger(value);
    UNPROTECT(2);
    return out;
}

static void mark_released(SEXP x) {
    SEXP done = PROTECT(Rf_ScalarLogical(TRUE));
    Rf_defineVar(Rf_install("done"), done, R_ExternalPtrProtected(x));
    UNPROTECT(1);
}

static SEXP native_with_finalizer(SEXP env) {
    SEXP token = PROTECT(R_MakeExternalPtr(NULL, R_NilValue, env));
    R_RegisterCFinalizerEx(token, mark_released, FALSE);
    UNPROTECT(1);
    return token;
}

/* Public R_Calloc storage belongs to the DLL until R_Free, even when
   the two calls run on different interpreters. */
static SEXP native_store(SEXP token) {
    if (token == R_NilValue) {
        int *p = R_Calloc(1, int);
        *p = 42;
        return R_MakeExternalPtr(p, R_NilValue, R_NilValue);
    }
    int *p = R_Realloc(R_ExternalPtrAddr(token), 2, int);
    p[1] = p[0] + 1;
    SEXP result = PROTECT(Rf_ScalarInteger(p[1]));
    R_Free(p);
    R_ClearExternalPtr(token);
    R_SetExternalPtrProtected(token, result);
    UNPROTECT(1);
    return R_NilValue;
}

static SEXP native_stored(SEXP token) {
    if (R_ExternalPtrAddr(token)) Rf_error("storage still live");
    return R_ExternalPtrProtected(token);
}

static SEXP native_hold(SEXP x) {
    return R_MakeExternalPtr(NULL, R_NilValue, x);
}

/* The address is opaque to R's collector. Only R_PreserveObject keeps
   the value live between the two calls. */
static SEXP native_keep(SEXP value) {
    SEXP token = PROTECT(R_MakeExternalPtr(value, R_NilValue, R_NilValue));
    R_PreserveObject(value);
    UNPROTECT(1);
    return token;
}

static SEXP native_take(SEXP token) {
    SEXP value = R_ExternalPtrAddr(token);
    if (!value) Rf_error("already released");
    PROTECT(value);
    R_ClearExternalPtr(token);
    R_ReleaseObject(value);
    UNPROTECT(1);
    return value;
}

static SEXP native_binding_type(SEXP sym, SEXP env) {
    return Rf_ScalarInteger(R_GetBindingType(sym, env));
}

static SEXP saved_value;
static SEXP native_saved(SEXP value) {
    if (value != R_NilValue) {
        if (saved_value) R_ReleaseObject(saved_value);
        R_PreserveObject(value);
        saved_value = value;
        return R_NilValue;
    }
    return saved_value ? saved_value : R_NilValue;
}

static SEXP native_has_saved(void) {
    return Rf_ScalarLogical(saved_value != NULL);
}

static SEXP native_dot_field(SEXP env, SEXP field) {
    switch (Rf_asInteger(field)) {
    case 0: return Rf_ScalarInteger(R_GetDotType(1, env));
    case 1: return R_DotDelayedExpression(1, env);
    case 2: return R_DotDelayedEnvironment(1, env);
    case 3: return R_DotForcedExpression(1, env);
    default: Rf_error("invalid field");
    }
}

static SEXP native_binding_field(SEXP sym, SEXP env, SEXP field) {
    switch (Rf_asInteger(field)) {
    case 1: return R_DelayedBindingExpression(sym, env);
    case 2: return R_DelayedBindingEnvironment(sym, env);
    case 3: return R_ForcedBindingExpression(sym, env);
    case 4: return R_ActiveBindingFunction(sym, env);
    default: Rf_error("invalid field");
    }
}

static SEXP native_set_call(SEXP token, SEXP x) {
    SEXP call = R_ExternalPtrProtected(token);
    SETCADR(call, Rf_duplicate(x));
    return R_NilValue;
}

static SEXP native_roundtrip(SEXP caller, SEXP f, SEXP value) {
    if (R_GetCurrentEnv() != caller)
        Rf_error("lost the calling frame");
    SEXP call = PROTECT(Rf_lang2(f, value));
    SEXP result = PROTECT(Rf_allocVector(VECSXP, 2));
    SET_VECTOR_ELT(result, 0, Rf_ScalarLogical(
        pthread_equal(initializing_thread, pthread_self())));
    SET_VECTOR_ELT(result, 1, Rf_eval(call, caller));
    R_PreserveObject(result);
    UNPROTECT(2);
    R_gc();
    R_ReleaseObject(result);
    return result;
}

/* A front end can run R code when a blocking wait processes events.
   Restore the previous hook before the callback can process more events. */
static void (*previous_poll)(void);
static SEXP poll_action;
static void poll_once(void) {
    ptr_R_ProcessEvents = previous_poll;
    SEXP f = PROTECT(poll_action);
    R_ReleaseObject(f);
    poll_action = NULL;
    native_callback(f);
    UNPROTECT(1);
}
static SEXP native_on_poll(SEXP x, SEXP f) {
    if (poll_action) Rf_error("a poll callback is already registered");
    R_PreserveObject(f);
    poll_action = f;
    previous_poll = ptr_R_ProcessEvents;
    ptr_R_ProcessEvents = poll_once;
    return x;
}

static SEXP native_readable(SEXP fd) {
    struct pollfd p = { Rf_asInteger(fd), POLLIN, 0 };
    if (poll(&p, 1, 0) < 0 || (p.revents & (POLLERR | POLLNVAL)))
        Rf_error("invalid completion descriptor");
    return Rf_ScalarLogical((p.revents & POLLIN) != 0);
}

/* Only the poll syscall runs outside the native pause. Do not use any
   R API or touch any R objects in this section. */
static void wait_for_activity(void *data) {
    poll(data, 2, 5000);
}

static SEXP native_idle(SEXP fd, SEXP submit, SEXP ready, SEXP collect) {
    typedef int (*host_wait)(void (*)(void *), void *);
    host_wait idle = (host_wait) R_GetCCallable("base", "R_ThreadWait_v1");
    /* poll ignores the second descriptor for a pool-only wait. */
    if (XLENGTH(fd) < 1 || XLENGTH(fd) > 2)
        Rf_error("expected a pool descriptor and optionally an event set");
    struct pollfd p[2] = {
        { INTEGER_ELT(fd, 0), POLLIN, 0 },
        { XLENGTH(fd) == 2 ? INTEGER_ELT(fd, 1) : -1, POLLIN, 0 }
    };
    SEXP result = PROTECT(native_callback(submit));
    do {
        if (!idle(wait_for_activity, p))
            Rf_error("cannot release an enclosing native scope");
        if (!((p[0].revents | p[1].revents) & POLLIN))
            Rf_error("no activity during native wait");
        /* The worker is parked again. Collect before an R evaluation
           checkpoint can service a request or publish the result. */
        if (Rf_asLogical(collect)) R_gc();
    } while (ready != R_NilValue && !Rf_asLogical(native_callback(ready)));
    UNPROTECT(1);
    return result;
}
/* Elements exist only for the duration of the caller's reference.
   There is no backing list for the collector to trace. */
static R_altrep_class_t lazy_list, lazy_strings, lazy_raw;
static R_xlen_t lazy_length(SEXP x) {
    return Rf_asInteger(R_altrep_data1(x));
}
static SEXP lazy_element(SEXP x, R_xlen_t i) {
    SEXP index = PROTECT(Rf_ScalarInteger((int)i + 1));
    SEXP call = PROTECT(Rf_lang2(R_altrep_data2(x), index));
    SEXP value = Rf_eval(call, R_GlobalEnv);
    UNPROTECT(2);
    return value;
}
static SEXP native_lazy_list(SEXP n, SEXP fun) {
    return R_new_altrep(lazy_list, n, fun);
}
static SEXP lazy_string(SEXP x, R_xlen_t i) {
    SEXP value = PROTECT(lazy_element(x, i));
    SEXP element = STRING_ELT(value, 0);
    UNPROTECT(1);
    return element;
}
static SEXP native_lazy_strings(SEXP n, SEXP fun) {
    return R_new_altrep(lazy_strings, n, fun);
}
static Rbyte lazy_byte(SEXP x, R_xlen_t i) {
    SEXP value = PROTECT(lazy_element(x, i));
    Rbyte element = RAW_ELT(value, 0);
    UNPROTECT(1);
    return element;
}
static SEXP native_lazy_raw(SEXP n, SEXP fun) {
    return R_new_altrep(lazy_raw, n, fun);
}

/* The length method can re-enter R before a caller writes the data. */
static R_altrep_class_t integer_view;
static R_xlen_t view_length(SEXP x) {
    native_callback(R_altrep_data2(x));
    return XLENGTH(R_altrep_data1(x));
}
static void *view_data(SEXP x, Rboolean writable) {
    return INTEGER(R_altrep_data1(x));
}
static SEXP native_integer_view(SEXP x, SEXP on_length) {
    SEXP data = PROTECT(Rf_duplicate(x));
    SEXP view = R_new_altrep(integer_view, data, on_length);
    UNPROTECT(1);
    return view;
}

static SEXP native_nargs(SEXP args) {
    return Rf_ScalarInteger(Rf_length(CDR(args)));
}
static void native_thread(int *x) {
    *x = pthread_equal(initializing_thread, pthread_self()) != 0;
}
static SEXP native_external_thread(SEXP args) {
    return Rf_ScalarLogical(pthread_equal(initializing_thread, pthread_self()) != 0);
}
static void native_increment(int *x) { ++*x; }
static SEXP native_uniform(void) {
    /* The public draw can be reached without a preceding GetRNGstate,
       e.g. from a library's RNG callback. */
    double first = unif_rand();
    GetRNGstate();
    double second = unif_rand();
    PutRNGstate();
    SEXP out = PROTECT(Rf_allocVector(REALSXP, 2));
    REAL(out)[0] = first;
    REAL(out)[1] = second;
    UNPROTECT(1);
    return out;
}

static const R_CMethodDef c_methods[] = {
    {"native_cthread", (DL_FUNC) &native_thread, 1, NULL},
    {"native_increment", (DL_FUNC) &native_increment, 1, NULL},
    {NULL, NULL, 0, NULL}
};
static const R_FortranMethodDef fortran_methods[] = {
    {"native_fthread", (DL_FUNC) &native_thread, 1, NULL},
    {"native_inc", (DL_FUNC) &native_increment, 1, NULL},
    {NULL, NULL, 0, NULL}
};
static const R_ExternalMethodDef external_methods[] = {
    {"native_external_thread", (DL_FUNC) &native_external_thread, 0},
    {"native_nargs", (DL_FUNC) &native_nargs, -1},
    {NULL, NULL, 0}
};
static const R_CallMethodDef methods[] = {
    {"native_uniform", (DL_FUNC) &native_uniform, 0},
    {"native_unspecified", (DL_FUNC) &native_callback, -1},
    {"native_lazy_list", (DL_FUNC) &native_lazy_list, 2},
    {"native_lazy_strings", (DL_FUNC) &native_lazy_strings, 2},
    {"native_lazy_raw", (DL_FUNC) &native_lazy_raw, 2},
    {"native_integer_view", (DL_FUNC) &native_integer_view, 2},
    {"native_readable", (DL_FUNC) &native_readable, 1},
    {"native_on_poll", (DL_FUNC) &native_on_poll, 2},
    {"native_idle", (DL_FUNC) &native_idle, 4},
    {"native_mutate", (DL_FUNC) &native_mutate, 2},
    {"native_replace_strings", (DL_FUNC) &native_replace_strings, 1},
    {"native_clear_first", (DL_FUNC) &native_clear_first, 1},
    {"native_shared_elements", (DL_FUNC) &native_shared_elements, 1},
    {"native_set_attribute", (DL_FUNC) &native_set_attribute, 3},
    {"native_materialized", (DL_FUNC) &native_materialized, 1},
    {"native_callback", (DL_FUNC) &native_callback, 1},
    {"native_compute", (DL_FUNC) &native_compute, 3},
    {"native_with_finalizer", (DL_FUNC) &native_with_finalizer, 1},
    {"native_store", (DL_FUNC) &native_store, 1},
    {"native_stored", (DL_FUNC) &native_stored, 1},
    {"native_set_call", (DL_FUNC) &native_set_call, 2},
    {"native_hold", (DL_FUNC) &native_hold, 1},
    {"native_keep", (DL_FUNC) &native_keep, 1},
    {"native_parse", (DL_FUNC) &native_parse, 1},
    {"native_take", (DL_FUNC) &native_take, 1},
    {"native_binding_type", (DL_FUNC) &native_binding_type, 2},
    {"native_saved", (DL_FUNC) &native_saved, 1},
    {"native_has_saved", (DL_FUNC) &native_has_saved, 0},
    {"native_dot_field", (DL_FUNC) &native_dot_field, 2},
    {"native_binding_field", (DL_FUNC) &native_binding_field, 3},
    {"native_roundtrip", (DL_FUNC) &native_roundtrip, 3},
    {"native_custom_vector", (DL_FUNC) &native_custom_vector, 2},
    {"native_custom_connection", (DL_FUNC) &native_custom_connection, 0},
    {"native_custom_stats", (DL_FUNC) &native_custom_stats, 0},
    {NULL, NULL, 0}
};
void attribute_visible R_init_threadpolicy(DllInfo *dll) {
    initializing_thread = pthread_self();
    lazy_list = R_make_altlist_class("lazy_list", "threadpolicy", dll);
    R_set_altrep_Length_method(lazy_list, lazy_length);
    R_set_altlist_Elt_method(lazy_list, lazy_element);
    lazy_strings = R_make_altstring_class("lazy_strings", "threadpolicy", dll);
    R_set_altrep_Length_method(lazy_strings, lazy_length);
    R_set_altstring_Elt_method(lazy_strings, lazy_string);
    lazy_raw = R_make_altraw_class("lazy_raw", "threadpolicy", dll);
    R_set_altrep_Length_method(lazy_raw, lazy_length);
    R_set_altraw_Elt_method(lazy_raw, lazy_byte);
    integer_view = R_make_altinteger_class("integer_view", "threadpolicy", dll);
    R_set_altrep_Length_method(integer_view, view_length);
    R_set_altvec_Dataptr_method(integer_view, view_data);
    R_registerRoutines(dll, c_methods, methods, fortran_methods, external_methods);
    R_useDynamicSymbols(dll, FALSE);
}
