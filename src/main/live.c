/* Direct evaluation of closures in the session object space. */
#ifndef _GNU_SOURCE
# define _GNU_SOURCE 1
#endif
#ifdef HAVE_CONFIG_H
# include <config.h>
#endif
#define R_USE_SIGNALS 1
#include <Defn.h>
#include <Internal.h>
#include <R_ext/Random.h>

#if defined(R_LIVE_OWNER) || defined(R_LIVE_HEAP)
#include "arithmetic.h"

/* One list with two sets of addresses. The session owns R_FunTab. The
   worker calls only the local implementations paired with its entries. */
#ifdef R_LIVE_OWNER
attribute_hidden const CCODE R_live_primitives[] =
#else
extern attribute_hidden const CCODE R_live_primitives[];
static SEXP live_sleep(SEXP, SEXP, SEXP, SEXP);
static const CCODE worker_primitives[] =
#endif
{
#ifdef R_LIVE_OWNER
    do_syssleep,
#else
    live_sleep,
#endif
    do_if, do_begin, do_paren, do_set, do_while, do_for, do_repeat, do_break,
    do_function, do_return, do_invisible, do_internal, do_quote, do_arith,
    do_relop, do_logic, do_logic2, do_colon, do_seq_len, do_seq_along,
    do_length, do_lengthgets, do_math1, do_log, do_log1arg, do_summary, do_abs, do_makelist,
    do_Math2, do_math2, do_math3, do_cum, do_complex, do_cmathfuns,
    do_subset, do_subset2, do_subset3, do_subassign, do_subassign2,
    do_subassign3, do_is, do_isna, do_isfinite, do_makevector, do_newenv,
    do_envir, do_stop, do_dotsLength, do_dotsNames, do_dotsElt, do_lapply,
    do_isvector, do_typeof, do_inherits, do_asatomic, do_islistfactor,
    do_unlist, do_paste, do_filepath, do_sprintf, do_gettext, do_names,
    do_thread_wait, do_thread_wait_any, do_thread_status, do_thread_events,
    do_format, do_formatinfo, do_nchar, do_diag, do_isnan, do_isinfinite, do_lapack,
    do_substr, do_substrgets, do_startsWith, do_tolower, do_chartr,
    do_strtoi, do_strtrim, do_strrep,
    do_encoding, do_setencoding, do_enc2, do_encodeString, do_formatC,
    do_basename, do_dirname, do_pathexpand,
    do_forceAndCall, do_mapply, do_tilde, do_isNSEnv, do_envirgets,
#ifdef HAVE_PCRE2
    do_strsplit, do_grep, do_gsub, do_regexpr, do_regexec, do_abbrev,
#endif
    do_parentframe, do_emptyenv, do_baseenv, do_globalenv, do_withVisible, do_c, do_bind,
    do_missing, do_addCondHands, do_onexit, do_warning, do_getRestart, do_invokeRestart,
    do_match, do_logic3, do_attributes, do_attributesgets, do_nargs, do_parentenv,
    do_usemethod, R_do_data_class, do_call, do_docall, do_ascall,
    do_colon2, do_colon3, do_getNSValue,
    do_signalCondition, do_dfltWarn, do_dfltStop, do_addRestart, do_dotcall, do_External,
    do_getRegNS, do_getNSRegistry, do_nextmethod, do_unclass,
    do_asCharacterFactor, do_primitive, do_get, do_mget, do_pos2env,
    do_as_environment, do_assign, do_list2env, do_remove, do_sys, do_matchcall,
    do_vapply, do_rapply, do_eapply, do_env2list, do_ls, do_asvector, do_substitute,
    do_expression, do_eval,
    do_delayed, do_lockEnv, do_envIsLocked, do_lockBnd, do_bndIsLocked,
    do_mkActiveBnd, do_bndIsActive, do_activeBndFun, do_getOption,
    do_dim, do_dimgets, do_dimnames, do_dimnamesgets, do_attr, do_attrgets,
    do_class, do_classgets, R_do_set_class, do_namesgets,
    do_matrix, do_array, do_aperm, do_drop, do_rowscols, do_transpose,
    do_matprod, do_colsum, do_pmatch, do_anyNA, do_identical, do_switch,
    do_formals, do_body, do_deparse, do_rep, do_rep_int, do_rep_len, do_seq, do_sequence,
    do_qsort, do_psort, do_sort, do_sorted_fpass, do_isunsorted,
    do_order, do_rank, do_xtfrm, do_wrap_meta, do_radixsort,
    do_gc, do_gctorture, do_gctorture2, do_shortRowNames, do_copyDFattr,
    do_lengths, do_duplicated, do_which, do_makeunique, do_makenames, do_nzchar,
    do_subset_dflt, do_subset2_dflt, do_levelsgets, do_split, do_storage_mode,
    do_tabulate, do_bincode, do_findinterval, do_pmin, do_options,
    do_systime, do_proctime, do_setseed, do_RNGkind, do_sample, do_sample2
};
#endif

#ifdef R_LIVE_HEAP
#include "RBufferUtils.h"
#include <Rthreadbridge.h>
#include <pthread.h>
#include <math.h>
#include <errno.h>
#include <time.h>

attribute_hidden _Thread_local RLiveInterpreter *R_live;
attribute_hidden R_THREAD_LOCAL struct RCNTXT *R_thread_pointer_owner;

static SEXP set_private_attribute(SEXP x, SEXP name, SEXP value)
{
    if (R_LIVE_FOREIGN(x)) R_live_fail("cannot modify a shared object");
    return setAttrib(x, name, value);
}

static void *private_data(SEXP x)
{
    if (R_LIVE_FOREIGN(x)) R_live_fail("cannot modify a shared object");
    return DATAPTR(x);
}

/* The partial link binds each entry to the worker copy. ScalarLogical
   only selects one of the session's immutable constants. */
attribute_hidden const RLiveAPI R_live_api = {
    .push = Rf_protect, .pop = Rf_unprotect, .allocate = Rf_allocVector,
    .evaluate = Rf_eval, .references = REFCNT, .copy_no_ts = Rf_copyMostAttribNoTs,
    .scratch = R_alloc, .named = Rf_mkNamed, .integer_scalar = Rf_ScalarInteger,
    .scratch_top = vmaxget, .scratch_reset = vmaxset,
    .intern_string = Rf_installTrChar, .native_string = Rf_translateChar,
    .utf8_string = Rf_translateCharUTF8, .one_line = Rf_deparse1line,
    .string_scalar = Rf_ScalarString, .string = Rf_mkString, .intern = R_live_intern,
    .as_logical = Rf_asLogical, .as_char = Rf_asChar,
    .push_index = R_ProtectWithIndex, .replace_index = R_Reprotect,
    .as_real = Rf_asReal, .uniform = unif_rand,
    .matrix = Rf_allocMatrix, .real_scalar = Rf_ScalarReal,
    .as_integer = Rf_asInteger, .as_bool = Rf_asBool,
    .is_numeric = Rf_isNumeric, .is_factor = Rf_isFactor, .is_matrix = Rf_isMatrix,
    .coerce = Rf_coerceVector, .copy_object = Rf_duplicate,
    .copy_shallow = Rf_shallow_duplicate,
    .read_data = DATAPTR_RO, .maybe_data = DATAPTR_OR_NULL, .write_data = private_data,
    .get_logical = LOGICAL_ELT, .get_integer = INTEGER_ELT, .get_real = REAL_ELT,
    .get_complex = COMPLEX_ELT, .get_raw = RAW_ELT,
    .put_logical = SET_LOGICAL_ELT, .put_integer = SET_INTEGER_ELT, .put_real = SET_REAL_ELT,
    .put_complex = SET_COMPLEX_ELT, .put_raw = SET_RAW_ELT,
    .read_string = STRING_ELT, .write_string = SET_STRING_ELT,
    .copy_attributes = SHALLOW_DUPLICATE_ATTRIB, .get_attribute = Rf_getAttrib,
    .get_option = Rf_GetOption1,
    .set_attribute = set_private_attribute, .rows = Rf_nrows, .cols = Rf_ncols,
    .set_attributes = SET_ATTRIB, .set_object_bit = SET_OBJECT,
    .object_length = Rf_length, .vector_length = LENGTH, .size = XLENGTH,
    .element = VECTOR_ELT, .set_element = SET_VECTOR_ELT,
    .pair = Rf_cons, .set_car = SETCAR, .set_cdr = SETCDR, .set_tag = SET_TAG,
    .pair_to_vector = Rf_PairToVectorList, .duplicates = Rf_duplicated,
    .raise_error = R_live_error, .raise_warning = R_live_warning,
    .fail = R_live_fail, .interrupt = R_CheckUserInterrupt,
    .check_stack = R_CheckStack2
};

/* The parser's constructors allocate on the session heap. The worker
   evaluator only needs logical values and can use the shared constants. */
SEXP mkTrue(void) { return R_TrueValue; }
SEXP mkFalse(void) { return R_FalseValue; }

/* The Unix implementation uses a static buffer, environment variables
   and the account database. Keep the expanded string on the R heap. */
const char *R_ExpandFileName(const char *path)
{
    if (path[0] != '~') return path;
    SEXP key = PROTECT(mkChar(path));
    SEXP result = R_live_lookup(key, R_NilValue, LIVE_EXPAND_PATH);
    UNPROTECT(1);
    return CHAR(result);
}

/* Sortedness and absence of NAs are optional hints. Leave a worker's
   result as an ordinary vector instead of constructing a mutable ALTREP
   wrapper belonging to the session. */
attribute_hidden SEXP do_wrap_meta(SEXP call, SEXP op, SEXP args, SEXP env)
{
    checkArity(op, args);
    return CAR(args);
}

attribute_hidden void R_live_checkpoint(void)
{
    if (R_live_cancelled(R_live->job))
        R_live_fail("background computation cancelled");
}

attribute_hidden void R_thread_eval_interrupt(struct RCNTXT *owner)
{
    /* A loop over local data can keep its operators for this invocation. */
    RLiveContext *c = R_live->context;
    memset(c->values, 0, sizeof(c->values));
    R_CheckUserInterrupt();
}

/* Keep bytecode translations and storage behind borrowed data pointers
   reachable for the entire invocation. */
attribute_hidden SEXP R_live_translate(SEXP key, SEXP (*translate)(SEXP))
{
    RLiveContext *c = R_live->context;
    for (SEXP p = c->translations; p != R_NilValue; p = CDDR(p))
        if (CAR(p) == key) return CADR(p);
    PROTECT(key);
    SEXP value = PROTECT(translate(key));
    SEXP entry = PROTECT(CONS(value, c->translations));
    c->translations = CONS(key, entry);
    UNPROTECT(3);
    return value;
}

/* Short-lived C allocations and compiled patterns cannot be reached by
   either R collector. An R handler may recover inside the same job.
   Release only objects whose allocating context is being abandoned.
   Destructors must neither allocate in R nor signal a condition. */
typedef struct RLiveResource {
    void *ptr;
    void (*release)(void *);
    RCNTXT *owner;
    struct RLiveResource *next;
} RLiveResource;

attribute_hidden void *R_live_track(void *ptr, void (*release)(void *))
{
    if (!ptr) return NULL;
    RLiveResource *r = malloc(sizeof(*r));
    if (!r) {
        release(ptr);
        R_live_fail("cannot record a worker allocation");
    }
    RLiveResource **head = &R_live->context->resources;
    *r = (RLiveResource) {ptr, release, R_GlobalContext, *head};
    *head = r;
    return ptr;
}

attribute_hidden void R_live_untrack(const void *ptr)
{
    if (!ptr) return;
    RLiveResource **link = &R_live->context->resources;
    while (*link && (*link)->ptr != ptr) link = &(*link)->next;
    if (!*link) R_live_fail("unknown worker allocation");
    RLiveResource *r = *link;
    *link = r->next;
    free(r);
}

attribute_hidden void R_live_unwind(RCNTXT *owner)
{
    RLiveResource **head = &R_live->context->resources;
    while (*head && (!owner || (*head)->owner == owner)) {
        RLiveResource *r = *head;
        *head = r->next;
        r->release(r->ptr);
        free(r);
    }
}

attribute_hidden void R_live_vfail(const char *fmt, va_list ap)
{
    RLiveJob *job = R_live->job;
    vsnprintf(job->message, job->capacity, fmt, ap);
    R_live_unwind(NULL);
    longjmp(R_live->escape, 1);
}

attribute_hidden void R_live_fail(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    R_live_vfail(fmt, ap);
}

/* Use a monotonic clock and service cooperative cancellation. A worker
   must never run the host's input handlers during Sys.sleep(). */
static SEXP live_sleep(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    double time = asReal(CAR(args));
    if (!R_FINITE(time) || time < 0) R_live_fail("invalid sleep time");
    struct timespec start, now;
    clock_gettime(CLOCK_MONOTONIC, &start);
    for (;;) {
        R_live_checkpoint();
        clock_gettime(CLOCK_MONOTONIC, &now);
        double left = time - (now.tv_sec - start.tv_sec)
            - (now.tv_nsec - start.tv_nsec) * 1e-9;
        if (left <= 0) break;
        struct timespec pause = {0, left > 0.01 ? 10000000L : (long)(left * 1e9)};
        if (nanosleep(&pause, NULL) && errno != EINTR)
            R_live_fail("worker sleep failed");
    }
    return R_NilValue;
}

static SEXP unsupported(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    R_live_fail("'%s' is not supported in a shared-heap worker", PRIMNAME(op));
}

/* Resolve the primitive policy once. A function supplied as an argument
   and a compiled .Internal call use the same entry as a named call. */
static CCODE worker_entry(const FUNTAB *op)
{
    size_t n = sizeof(worker_primitives) / sizeof(*worker_primitives);
    for (size_t i = 0; i < n; i++) {
        if (op->cfun != R_live_primitives[i]) continue;
        CCODE f = worker_primitives[i];
        if (f == op->cfun) return unsupported; /* no worker implementation */
        if (f == do_attrgets && op->code != 0) return unsupported; /* @<- */
        if (f == do_thread_events && op->code != 3) return unsupported; /* pending only */
        if (f == R_do_data_class && op->code == 1) return unsupported; /* .cache_class */
        /* Rank distributions keep process-wide work tables. Only the
           Bessel functions need the three-argument entry point here. */
        if (f == do_math2 && op->code >= 21 && op->code <= 23) return unsupported;
        if (f == do_math3 && op->code != 43 && op->code != 44) return unsupported;
        if (f == do_lapack && op->code >= 1000) return unsupported; /* library probes */
        return f;
    }
    return unsupported;
}

attribute_hidden void R_live_init_evaluator(void)
{
    for (int i = 0; R_FunTab[i].name; i++)
        R_live_dispatch[i] = worker_entry(&R_FunTab[i]);
    R_live_init_bytecode();
}

/* Private bindings have already been checked. Only cache the session's
   answer, never a location in its mutable hash chains. */
attribute_hidden SEXP R_live_lookup(SEXP env, SEXP symbol, RLiveLookup mode)
{
    RLiveContext *c = R_live->context;
    /* A global write can affect lookup through any child frame. Each
       worker drops its own cached answers. Earlier loans stay rooted. */
    unsigned long writes = atomic_load_explicit(&R_live_global_writes,
                                                memory_order_acquire);
    if (writes != c->global_writes) {
        memset(c->values, 0, sizeof(c->values));
        memset(c->functions, 0, sizeof(c->functions));
        c->global_writes = writes;
    }
    RLiveBinding *cache = mode == LIVE_FUNCTION ? c->functions : c->values;
    size_t n = sizeof(c->values) / sizeof(*c->values);
    size_t first = (((uintptr_t)symbol >> 4) ^ ((uintptr_t)env >> 4) ^ mode) % n;
    size_t i = first;
    do {
        RLiveBinding *entry = &cache[i];
        if (!entry->symbol) break;
        if (entry->symbol == symbol && entry->env == env && entry->mode == mode)
            return entry->value;
        i = (i + 1) % n;
    } while (i != first);
    RLiveJob *job = R_live->job;
    job->env = env;
    job->symbol = symbol;
    job->mode = mode;
    job->failure = NULL;
    R_live_request(job);
    /* The worker may edit a private vector of mget keys in place. */
    if (mode != LIVE_MGET && !job->failure &&
        job->value != R_UnboundValue && job->value != R_MissingArg)
        cache[i] = (RLiveBinding){env, symbol, job->value, mode};
    R_live_checkpoint();
    if (job->failure && !isSymbol(symbol))
        R_live_fail("%s", job->failure);
    if (job->failure)
        R_live_fail("%s '%s' in a shared-heap worker", job->failure,
                    CHAR(PRINTNAME(symbol)));
    SEXP value = job->value;
    job->env = job->symbol = job->value = NULL;
    return value;
}

/* Experiment limited to single, ordinary strings in the global frame.
   Never publish the worker's private STRSXP. */
attribute_hidden void R_live_publish_string(SEXP name, SEXP value)
{
    if (TYPEOF(value) != STRSXP || ALTREP(value) || XLENGTH(value) != 1 ||
        ATTRIB(value) != R_NilValue)
        R_live_fail("expected a plain character scalar");
    SEXP string = STRING_ELT(value, 0);
    if (R_live_owns(string)) R_live_fail("expected an interned session string");
    RLiveJob *job = R_live->job;
    job->mode = LIVE_GLOBAL_STRING;
    job->env = R_GlobalEnv;
    job->symbol = name;
    job->value = string;
    job->failure = NULL;
    R_live_request(job);
    R_live_checkpoint();
    job->env = job->symbol = job->value = NULL;
    if (job->failure) R_live_fail("%s", job->failure);
}

attribute_hidden SEXP R_live_intern(const char *text, int n, cetype_t encoding)
{
    RLiveJob *job = R_live->job;
    job->mode = n < 0 ? LIVE_INSTALL : LIVE_STRING;
    job->text = text;
    job->length = n;
    job->encoding = encoding;
    job->failure = NULL;
    R_live_request(job);
    R_live_checkpoint();
    if (job->failure) R_live_fail("cannot intern string in a shared-heap worker");
    SEXP value = job->value;
    job->text = NULL;
    job->value = NULL;
    return value;
}

static SEXP inspect_future(SEXP future, RLiveLookup mode)
{
    if (TYPEOF(future) != EXTPTRSXP || !R_LIVE_FOREIGN(future))
        R_live_fail("expected a live native thread future");
    RLiveJob *job = R_live->job;
    job->env = future;
    job->mode = mode;
    job->failure = NULL;
    R_live_request(job);
    R_live_checkpoint();
    if (job->failure) R_live_fail("%s", job->failure);
    SEXP value = job->value;
    job->env = job->value = NULL;
    if (mode == LIVE_WAIT) R_Visible = job->visible;
    return value;
}

attribute_hidden SEXP do_thread_wait(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    return inspect_future(CAR(args), LIVE_WAIT);
}

attribute_hidden SEXP do_thread_wait_any(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP futures = CAR(args);
    if (TYPEOF(futures) != VECSXP) error("'futures' must be a list");
    R_xlen_t n = XLENGTH(futures);
    if (!n) return R_NilValue;
    /* A native call can replace elements of the original list while we
       are parked. Keep the selected handles on the worker's own heap. */
    SEXP held = PROTECT(allocVector(VECSXP, n));
    RTTask **tasks = (RTTask **) R_alloc(n, sizeof(*tasks));
    for (R_xlen_t i = 0; i < n; i++) {
        SEXP future = VECTOR_ELT(futures, i);
        tasks[i] = R_LIVE_FOREIGN(future) ? R_thread_future(future) : NULL;
        if (!tasks[i]) R_live_fail("expected a live native thread future");
        SET_VECTOR_ELT(held, i, future);
    }
    R_xlen_t first = R_live_wait_any(R_live->job, tasks, n);
    R_live_checkpoint();
    UNPROTECT(1);
    if (first < 0)
        R_live_fail("unresolved futures require an earlier running direct job, use then()");
    return ScalarReal((double) first + 1);
}

attribute_hidden SEXP do_thread_status(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    return inspect_future(CAR(args), PRIMVAL(op) ? LIVE_STATUS : LIVE_RESOLVED);
}

attribute_hidden SEXP do_thread_events(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP handle = CAR(args);
    int n = R_LIVE_FOREIGN(handle) ? R_live_event_count(handle) : -1;
    if (n < 0) R_live_fail("expected a live thread event set");
    return ScalarInteger(n);
}

static SEXP invoke_call(RLiveJob *);

static SEXP thread_condition(RLiveJob *job, SEXP error)
{
    /* A condition can be a session object, including a preallocated
       stack overflow error. Add the future class to a private copy. */
    SEXP cond = PROTECT(shallow_duplicate(error));
    SEXP classes = PROTECT(getAttrib(cond, R_ClassSymbol));
    int n = LENGTH(classes);
    SEXP tagged = PROTECT(allocVector(STRSXP, n + 1));
    SET_STRING_ELT(tagged, 0, mkChar("thread_error"));
    for (int i = 0; i < n; ++i) SET_STRING_ELT(tagged, i + 1, STRING_ELT(classes, i));
    setAttrib(cond, R_ClassSymbol, tagged);
    /* The scheduler only needs a summary for failed dependencies. */
    snprintf(job->message, job->capacity, "%s", CHAR(STRING_ELT(VECTOR_ELT(cond, 0), 0)));
    UNPROTECT(3);
    return cond;
}

static void run_call(RLiveJob *job)
{
    RLiveContext *c = R_live->context;
    RCNTXT top = {0};
    top.cloenv = top.sysparent = R_GlobalEnv;
    top.call = top.callfun = top.conexit = top.promargs = R_NilValue;
    c->global = c->toplevel = c->session = &top;
    c->handlers = c->restarts = c->source = c->warnings = R_NilValue;
    c->returned = c->current = c->bcbody = c->translations = R_NilValue;
    c->limit = c->keep = job->expressions;
    c->gc_enabled = 1;
    c->visible = TRUE;
    pthread_attr_t attr;
    void *stack;
    size_t size;
    if (pthread_getattr_np(pthread_self(), &attr))
        R_live_fail("cannot inspect worker stack");
    int error_code = pthread_attr_getstack(&attr, &stack, &size);
    pthread_attr_destroy(&attr);
    if (error_code) R_live_fail("cannot locate worker stack");
    c->start = (uintptr_t)stack + size;
    c->cstack = size - size / 10;
    R_live->stack_size = R_PPSSIZE;
    R_live->stack = malloc(R_PPSSIZE * sizeof(SEXP));
    c->bcbase = malloc(R_BCNODESTACKSIZE * sizeof(R_bcstack_t));
    if (!R_live->stack || !c->bcbase)
        R_live_fail("cannot allocate worker evaluation stacks");
    c->bctop = c->bcprotect = c->bccommitted = c->bcbase;
    c->bcend = c->bcbase + R_BCNODESTACKSIZE;
    R_live->heap = job->heap = R_live_create_heap();

    /* Ordinary errors unwind R contexts, including intermediate on.exit
       actions. The outer C escape remains for cancellation and runtime
       restrictions, where further R evaluation is unsafe. */
    RCNTXT boundary;
    begincontext(&boundary, CTXT_TOPLEVEL, R_NilValue, R_GlobalEnv,
                 R_GlobalEnv, R_NilValue, R_NilValue);
    c->toplevel = &boundary;
    SEXP value;
    if (SETJMP(boundary.cjmpbuf)) {
        job->failed = TRUE;
        value = thread_condition(job, R_ReturnedValue);
    }
    else value = invoke_call(job);
    PROTECT(value);
    job->visible = R_Visible;
    endcontext(&boundary);
    if (c->warnings != R_NilValue) {
        /* Keep a single graph for adoption, even for a foreign result
           such as NULL with locally allocated warning conditions. */
        int n = length(c->warnings);
        SEXP warnings = PROTECT(allocVector(VECSXP, n));
        for (SEXP p = c->warnings; p != R_NilValue; p = CDR(p))
            SET_VECTOR_ELT(warnings, --n, CAR(p));
        value = CONS(value, warnings);
        job->has_warnings = TRUE;
        UNPROTECT(1);
    }
    R_live_finish_heap(value);
    job->result = value;
    UNPROTECT(1);
}

static SEXP invoke_call(RLiveJob *job)
{
    /* Values have already been evaluated. In particular a symbol or a
       call supplied as data must not be evaluated a second time. */
    SEXP call = job->call;
    SEXP args = PROTECT(allocList(length(CDR(call))));
    SEXP p = args;
    for (SEXP a = CDR(call); a != R_NilValue; a = CDR(a), p = CDR(p)) {
        SEXP x = a == CDR(call) && job->parent_box ?
            VECTOR_ELT(job->parent_box, 0) : CAR(a);
        SETCAR(p, R_mkEVPROMISE(x, x));
        SET_TAG(p, TAG(a));
    }
    R_live_checkpoint();
    SEXP value;
    if (TYPEOF(CAR(call)) == CLOSXP) {
        SEXP extra = R_NilValue;
        if (job->map) {
            extra = PROTECT(CONS(job->dots, R_NilValue));
            SET_TAG(extra, R_DotsSymbol);
        }
        value = applyClosure(call, CAR(call), args, R_GlobalEnv, extra, TRUE);
        if (job->map) UNPROTECT(1);
    }
    else {
        /* Reuse ordinary builtin dispatch, including the primitive
           gate and visibility. The promises hold already evaluated data. */
        SEXP invocation = PROTECT(LCONS(CAR(call), args));
        value = eval(invocation, R_GlobalEnv);
        UNPROTECT(1);
    }
    UNPROTECT(1);
    return value;
}

static void evaluate_job(RLiveJob *job)
{
    if (!setjmp(R_live->escape)) run_call(job);
}

attribute_hidden int R_live_execute(RLiveJob *job, char *message, size_t capacity)
{
    R_PrintData printing = {0};
    struct RLiveBuffers buffers = {
        .bind.defaultSize = MAXELTSIZE, .paste.defaultSize = MAXELTSIZE,
        .character.defaultSize = MAXELTSIZE
    };
    RLiveContext ctx = { .printing = &printing, .decimal = job->outdec,
                         .buffers = &buffers };
    RLiveInterpreter interpreter = { .job = job, .context = &ctx };
    job->interpreter = R_live = &interpreter;
    job->message = message;
    job->capacity = capacity;
    evaluate_job(job);
    R_FreeStringBuffer(&buffers.bind);
    R_FreeStringBuffer(&buffers.paste);
    R_FreeStringBuffer(&buffers.character);
    free(ctx.rng);
    R_live_free_encoder();
    invalidate_cached_recodings();
    job->interpreter = NULL;
    free(R_live->stack);
    free(R_live->context->bcbase);
    R_live = NULL;
    return job->result != NULL && !job->failed;
}
#endif
