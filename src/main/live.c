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

#ifdef R_LIVE_RUNTIME
#include "arithmetic.h"

#include "RBufferUtils.h"
#include <pthread.h>
#include <math.h>
#include <errno.h>
#include <time.h>

attribute_hidden _Thread_local RLiveInterpreter *R_live;
attribute_hidden _Thread_local RLiveHeap *R_live_heap;

/* These primitives can operate on the calling interpreter's pages. */
static const CCODE concurrent[] = {
    do_syssleep,
    do_if, do_begin, do_paren, do_set, do_while, do_for, do_repeat, do_break,
    do_function, do_return, do_invisible, do_internal, do_quote, do_arith,
    do_relop, do_logic, do_logic2, do_colon, do_seq_len, do_seq_along,
    do_length, do_lengthgets, do_math1, do_log, do_log1arg, do_summary, do_abs, do_makelist,
    do_range, do_trunc, do_first_min, do_backsolve, do_compareNumericVersion,
    do_Math2, do_math2, do_math3, do_cum, do_complex, do_cmathfuns,
    do_subset, do_subset2, do_subset3, do_subassign, do_subassign2,
    do_subassign3, do_is, do_isna, do_isfinite, do_makevector, do_newenv,
    do_envir, do_stop, do_dotsLength, do_dotsNames, do_dotsElt, do_lapply,
    do_isvector, do_typeof, do_inherits, do_asatomic, do_islistfactor,
    do_unlist, do_paste, do_filepath, do_sprintf, do_gettext, do_names,
    do_thread_prepare, do_thread_background, do_thread_then,
    do_thread_wait, do_thread_wait_any, do_thread_status, do_thread_events,
    do_format, do_formatinfo, do_nchar, do_diag, do_isnan, do_isinfinite, do_lapack,
    do_substr, do_substrgets, do_startsWith, do_tolower, do_chartr,
    do_strtoi, do_strtrim, do_strrep,
    do_encoding, do_setencoding, do_enc2, do_encodeString, do_formatC,
    do_charToRaw, do_rawToChar, do_rawShift, do_rawToBits, do_intToBits,
    do_numToBits, do_packBits, do_bitwise, do_validUTF8, do_validEnc,
    do_basename, do_dirname, do_pathexpand, do_normalizepath, do_getwd,
    do_fileexists, do_fileaccess, do_direxists, do_tempdir, do_getenv,
    do_interactive, do_version,
    do_forceAndCall, do_mapply, do_tilde, do_isNSEnv, do_envirgets,
#ifdef HAVE_PCRE2
    do_strsplit, do_grep, do_gsub, do_regexpr, do_regexec, do_abbrev,
#endif
    do_parentframe, do_emptyenv, do_baseenv, do_globalenv, do_withVisible, do_c, do_bind,
    do_topenv, do_envirName, do_parentenvgets, do_allnames, do_args,
    do_missing, do_addCondHands, do_onexit, do_warning, do_getRestart, do_invokeRestart,
    do_match, do_logic3, do_attributes, do_attributesgets, do_nargs, do_parentenv,
    do_usemethod, R_do_data_class, do_call, do_docall, do_ascall,
    do_colon2, do_colon3, do_getNSValue,
    do_signalCondition, do_tryCatchHelper, do_dfltWarn, do_dfltStop, do_addRestart,
    do_dotcall, do_External,
    do_getRegNS, do_getNSRegistry, do_nextmethod, do_unclass,
    do_asCharacterFactor, do_primitive, do_get, do_mget, do_pos2env,
    do_as_environment, do_assign, do_list2env, do_remove, do_sys, do_matchcall,
    do_vapply, do_rapply, do_eapply, do_env2list, do_ls, do_asvector, do_substitute,
    do_expression, do_eval,
    do_delayed, do_lockEnv, do_envIsLocked, do_lockBnd, do_bndIsLocked,
    do_delayedBindingExpr, do_delayedBindingEnv, do_forcedBindingExpr,
    do_mkActiveBnd, do_bndIsActive, do_bindingType, do_activeBndFun, do_getOption,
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
    do_systime, do_proctime, do_sysgetpid,
    do_setseed, do_RNGkind, do_sample, do_sample2
};

/* Sortedness and absence of NAs are optional hints. Leave a worker's
   result as an ordinary vector instead of constructing a mutable ALTREP
   wrapper belonging to the session. */
static SEXP live_wrap_meta(SEXP call, SEXP op, SEXP args, SEXP env)
{
    checkArity(op, args);
    return CAR(args);
}

/* Keep the storage behind borrowed data pointers reachable until the
   invocation returns. The two halves of the vector hold keys and values. */
static void add_vector_view(RLiveInterpreter *c, SEXP key, SEXP value)
{
    SEXP table = c->vector_views;
    size_t n = table == R_NilValue ? 0 : STDVEC_LENGTH(table) / 2;
    size_t used = n ? STDVEC_TRUELENGTH(table) : 0;
    if (used == n / 2) {
        size_t size = n ? 2 * n : 32;
        SEXP next = PROTECT(allocVector(VECSXP, 2 * size));
        /* Like the protection stack, these slots only keep pointers
           alive. The wrapper remains the sole owner of locked data. */
        DISABLE_REFCNT(next);
        for (size_t i = 0; i < n; ++i) {
            SEXP x = VECTOR_ELT(table, i);
            if (x == R_NilValue) continue;
            size_t j = R_live_slot(STDVEC_DATAPTR(next), size, x, R_NilValue);
            SET_VECTOR_ELT(next, j, x);
            SET_VECTOR_ELT(next, size + j, VECTOR_ELT(table, n + i));
        }
        c->vector_views = table = next;
        n = size;
        UNPROTECT(1);
    }
    size_t i = R_live_slot(STDVEC_DATAPTR(table), n, key, R_NilValue);
    SET_VECTOR_ELT(table, i, key);
    SET_VECTOR_ELT(table, n + i, value);
    SET_TRUELENGTH(table, used + 1);
}

attribute_hidden SEXP R_live_new_view(SEXP key, SEXP (*materialize)(SEXP))
{
    PROTECT(key);
    SEXP value = PROTECT(materialize(key));
    add_vector_view(R_live, key, value);
    UNPROTECT(2);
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
    RLiveResource **head = &R_live->resources;
    *r = (RLiveResource) {ptr, release, R_GlobalContext, *head};
    *head = r;
    return ptr;
}

attribute_hidden void R_live_untrack(const void *ptr)
{
    if (!ptr) return;
    RLiveResource **link = &R_live->resources;
    while (*link && (*link)->ptr != ptr) link = &(*link)->next;
    /* A call may have switched to session allocation since entry. */
    if (!*link && !R_live_heap) return;
    if (!*link) R_live_fail("unknown worker allocation");
    RLiveResource *r = *link;
    *link = r->next;
    free(r);
}

attribute_hidden void R_live_unwind(RCNTXT *owner)
{
    RLiveResource **head = &R_live->resources;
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
    /* A hard escape skips the ordinary context unwind. After promotion
       even a newly forced promise may be visible to the caller. */
    if (job->promoted) R_unwindPromises(NULL);
    R_live_unwind(NULL);
    longjmp(*R_live->escape, 1);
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
    errorcall(call, "'%s' is not supported in a shared-heap worker", PRIMNAME(op));
}

/* Keep the original arguments, evaluation context and C stack. Once a
   primitive needs the session heap, subsequent calls can use it directly. */
static SEXP exclusive(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    R_live_exclusive();
    return R_FunTab[PRIMOFFSET(op)].cfun(call, op, args, rho);
}

typedef struct {
    SEXP call, op, args, env;
} HostPrimitive;

static SEXP invoke_primitive(void *data)
{
    HostPrimitive *p = data;
    return R_FunTab[PRIMOFFSET(p->op)].cfun(p->call, p->op, p->args, p->env);
}

static SEXP on_host(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    HostPrimitive p = { call, op, args, rho };
    return R_live_host_call(invoke_primitive, &p);
}

static SEXP live_wait(SEXP, SEXP, SEXP, SEXP);
static SEXP live_wait_any(SEXP, SEXP, SEXP, SEXP);
static SEXP live_status(SEXP, SEXP, SEXP, SEXP);
static SEXP live_events(SEXP, SEXP, SEXP, SEXP);

/* The instruction stream and implementation addresses are shared.
   Select variants only where the worker needs a different service. */
static CCODE worker_entry(const FUNTAB *op)
{
    CCODE f = op->cfun;
    /* Process changes use the real session state with all other
       interpreters parked. Nested callbacks already on the host stay there. */
    static const CCODE host[] = {
        do_dotCode, do_system, do_setwd, do_setenv, do_unsetenv,
        do_setlocale, do_ICUset, do_bindtextdomain, do_dynload, do_sink, do_setTimeLimit,
        do_cat, do_printdefault, do_dotcallgr, do_Externalgr, do_recordGraphics
    };
    for (size_t i = 0; i < sizeof(host) / sizeof(*host); i++)
        if (f == host[i]) return on_host;
    static const CCODE unsupported_ops[] = {
        do_quit, do_browser, do_sysbrowser, do_debug, do_trace, do_traceOnOff,
        do_readln, do_fileshow, do_filechoose,
        do_pipe, do_readEnviron, do_sysumask,
        do_setSessionTimeLimit, do_dynunload,
        do_attach, do_detach, do_addGlobHands, do_resetCondHands,
        do_bcprofstart, do_bcprofstop, do_enablejit, do_compilepkgs,
        do_setnumthreads, do_setmaxnumthreads,
        do_thread_cancel, do_thread_info
    };
    for (size_t i = 0; i < sizeof(unsupported_ops) / sizeof(*unsupported_ops); i++)
        if (f == unsupported_ops[i]) return unsupported;
    for (size_t i = 0; i < sizeof(concurrent) / sizeof(*concurrent); i++) {
        if (f != concurrent[i]) continue;
        if (f == do_syssleep) return live_sleep;
        if (f == do_wrap_meta) return live_wrap_meta;
        if (f == do_radixsort) return R_live_radixsort;
        if (f == do_thread_background && op->code) return unsupported; /* threadMap */
        if (f == do_thread_wait) return live_wait;
        if (f == do_thread_wait_any) return live_wait_any;
        if (f == do_thread_status) return live_status;
        if (f == do_thread_events) return op->code == 3 ? live_events : unsupported;
        if (f == do_attrgets && op->code != 0) return exclusive; /* @<- */
        if (f == R_do_data_class && op->code == 1) return exclusive; /* .cache_class */
        /* Rank distributions keep process-wide work tables. Only the
           Bessel functions need the three-argument entry point here. */
        if (f == do_math2 && op->code >= 21 && op->code <= 23) return exclusive;
        if (f == do_math3 && op->code != 43 && op->code != 44) return exclusive;
        if (f == do_lapack && op->code >= 1000) return exclusive; /* library probes */
        return f;
    }
    return exclusive;
}

attribute_hidden void R_live_init_evaluator(void)
{
    for (int i = 0; R_FunTab[i].name; i++)
        R_live_dispatch[i] = worker_entry(&R_FunTab[i]);
    R_init_c_handlers();
    R_live_init_bytecode();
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
    if (job->failure) R_live_fail("%s", job->failure);
    SEXP value = job->value;
    job->env = job->value = NULL;
    if (mode == LIVE_WAIT) R_Visible = job->visible;
    return value;
}

static SEXP live_wait(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP future = PROTECT(CAR(args));
    RTTask *task = R_LIVE_FOREIGN(future) ? R_thread_future(future) : NULL;
    if (!task) R_live_fail("expected a live native thread future");
    R_xlen_t first = R_live_wait_any(R_live->job, &task, 1);
    R_live_checkpoint();
    if (first < 0)
        R_live_fail("unresolved future must be an earlier running job or a child, use then()");
    SEXP value = inspect_future(future, LIVE_WAIT);
    UNPROTECT(1);
    return value;
}

static SEXP live_wait_any(SEXP call, SEXP op, SEXP args, SEXP rho)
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
        R_live_fail("unresolved futures require an earlier running job or a child, use then()");
    return ScalarReal((double) first + 1);
}

static SEXP live_status(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    return inspect_future(CAR(args), PRIMVAL(op) ? LIVE_STATUS : LIVE_RESOLVED);
}

static SEXP live_events(SEXP call, SEXP op, SEXP args, SEXP rho)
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

static void run_call(RLiveJob *job, RLiveStacks *stacks)
{
    RLiveInterpreter *c = R_live;
    RCNTXT top = {0};
    top.cloenv = top.sysparent = R_GlobalEnv;
    top.call = top.callfun = top.conexit = top.promargs = R_NilValue;
    c->global = c->toplevel = c->session = &top;
    c->handlers = c->restarts = c->source = c->warnings = R_NilValue;
    c->returned = c->current = c->bcbody = c->vector_views = R_NilValue;
    c->limit = c->keep = job->expressions;
    c->gc_enabled = 1;
    c->visible = TRUE;
    if (!stacks->start) {
        pthread_attr_t attr;
        void *stack;
        size_t size;
        if (pthread_getattr_np(pthread_self(), &attr))
            R_live_fail("cannot inspect worker stack");
        int error_code = pthread_attr_getstack(&attr, &stack, &size);
        pthread_attr_destroy(&attr);
        if (error_code) R_live_fail("cannot locate worker stack");
        stacks->start = (uintptr_t)stack + size;
        stacks->limit = size - size / 10;
    }
    c->start = stacks->start;
    c->cstack = stacks->limit;
    /* A child gets the unused tails of both stacks. The waiting caller
       keeps its stack pointers, so a collection can trace both frames. */
    RLiveInterpreter *outer = c->outer;
    c->stack_size = outer ? outer->stack_size - outer->stack_top : R_PPSSIZE;
    c->stack = outer ? outer->stack + outer->stack_top : stacks->protect;
    c->bcbase = outer ? outer->bctop : stacks->bytecode;
    c->bctop = c->bcprotect = c->bccommitted = c->bcbase;
    c->bcend = stacks->bytecode + R_BCNODESTACKSIZE;
    R_live_heap = c->heap = job->heap = R_live_begin_job(stacks->worker_index);
    job->preserved = R_NilValue;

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

static void evaluate_job(RLiveJob *job, RLiveStacks *stacks)
{
    jmp_buf escape;
    R_live->escape = &escape;
    if (!setjmp(escape)) run_call(job, stacks);
}

attribute_hidden int R_live_execute(RLiveJob *job, RLiveStacks *stacks)
{
    R_PrintData printing = {0};
    struct RLiveBuffers buffers = {
        .bind.defaultSize = MAXELTSIZE, .paste.defaultSize = MAXELTSIZE,
        .character.defaultSize = MAXELTSIZE, .string.defaultSize = MAXELTSIZE
    };
    RLiveInterpreter interpreter = {
        .job = job, .map = job->map, .outer = R_live, .printing = &printing,
        .decimal = job->outdec, .buffers = &buffers
    };
    job->interpreter = R_live = &interpreter;
    RLiveStreams streams = { .seed = job->seed, .index = 1, .previous = R_live_streams };
    R_live_streams = &streams;
    job->message = stacks->error;
    job->capacity = sizeof(stacks->error);
    evaluate_job(job, stacks);
    R_FreeStringBuffer(&buffers.bind);
    R_FreeStringBuffer(&buffers.paste);
    R_FreeStringBuffer(&buffers.character);
    R_live_end_streams(&streams);
    R_FreeStringBuffer(&buffers.string);
    invalidate_cached_recodings();
    R_thread_native_parent = NULL;
    /* Also rewind the cursor after a nonlocal exit or cancellation. */
    if (job->heap) R_live_finish_job(job);
    job->interpreter = NULL;
    R_live = interpreter.outer;
    R_live_heap = R_live ? R_live->heap : NULL;
    return job->result != NULL && !job->failed;
}
#endif
