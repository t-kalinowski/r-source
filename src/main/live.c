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
#include <sys/mman.h>
#include <ucontext.h>
#include <unistd.h>
#include <math.h>
#include <errno.h>
#include <time.h>
#ifdef __has_feature
# if __has_feature(thread_sanitizer)
#  define LIVE_TSAN
# elif __has_feature(address_sanitizer)
#  define LIVE_ASAN
# endif
#elif defined(__SANITIZE_THREAD__)
# define LIVE_TSAN
#elif defined(__SANITIZE_ADDRESS__)
# define LIVE_ASAN
#endif
#ifdef LIVE_TSAN
# include <sanitizer/tsan_interface.h>
#elif defined(LIVE_ASAN)
# include <sanitizer/common_interface_defs.h>
#endif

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
    do_envir, do_stop, do_geterrmessage, do_seterrmessage,
    do_dotsLength, do_dotsNames, do_dotsElt, do_lapply,
    do_isvector, do_typeof, do_inherits, do_asatomic, do_islistfactor,
    do_unlist, do_paste, do_filepath, do_sprintf, do_gettext, do_names,
    do_thread_background, do_thread_then,
    do_thread_wait, do_thread_wait_any, do_thread_status, do_thread_cancel, do_thread_events,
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
    do_systime, do_proctime, do_sysgetpid, do_Cstack_info,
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
        R_live_checkpoint(NULL);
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

static SEXP live_events(SEXP, SEXP, SEXP, SEXP);

/* Index the concurrent primitives once while building the dispatch table.
   As in opcode_slot, an odd table size spreads aligned addresses. */
enum { N_CONCURRENT = sizeof(concurrent) / sizeof(*concurrent),
       CONCURRENT_SLOTS = 2 * N_CONCURRENT + 1 };

static CCODE *concurrent_slot(CCODE *table, CCODE f)
{
    size_t i = (uintptr_t) f % CONCURRENT_SLOTS;
    while (table[i] && table[i] != f)
        i = (i + 1) % CONCURRENT_SLOTS;
    return &table[i];
}

/* The instruction stream and implementation addresses are shared.
   Select variants only where the worker needs a different service. */
static CCODE worker_entry(const FUNTAB *op, CCODE *table)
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
        do_setnumthreads, do_setmaxnumthreads, do_thread_info
    };
    for (size_t i = 0; i < sizeof(unsupported_ops) / sizeof(*unsupported_ops); i++)
        if (f == unsupported_ops[i]) return unsupported;
    if (*concurrent_slot(table, f)) {
        if (f == do_syssleep) return live_sleep;
        if (f == do_wrap_meta) return live_wrap_meta;
        if (f == do_radixsort) return R_live_radixsort;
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
    CCODE table[CONCURRENT_SLOTS] = {NULL};
    for (int i = 0; i < N_CONCURRENT; i++)
        *concurrent_slot(table, concurrent[i]) = concurrent[i];
    for (int i = 0; R_FunTab[i].name; i++)
        R_live_dispatch[i] = worker_entry(&R_FunTab[i], table);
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
    /* The scheduler only needs a summary for failed dependencies. A
       condition rethrown by wait() already has the future class. */
    snprintf(job->message, job->capacity, "%s", CHAR(STRING_ELT(VECTOR_ELT(error, 0), 0)));
    if (inherits(error, "thread_error")) return error;
    /* A condition can be a session object, including a preallocated
       stack overflow error. Add the future class to a private copy. */
    SEXP cond = PROTECT(shallow_duplicate(error));
    SEXP classes = PROTECT(getAttrib(cond, R_ClassSymbol));
    int n = LENGTH(classes);
    SEXP tagged = PROTECT(allocVector(STRSXP, n + 1));
    SET_STRING_ELT(tagged, 0, mkChar("thread_error"));
    for (int i = 0; i < n; ++i) SET_STRING_ELT(tagged, i + 1, STRING_ELT(classes, i));
    setAttrib(cond, R_ClassSymbol, tagged);
    UNPROTECT(3);
    return cond;
}

/* One anonymous mapping per active evaluation. Unused stack pages do
   not occupy physical memory. Leave a guard page past the native stack
   and reserve another ten percent for R's overflow handler. */
#define LIVE_STACK_SIZE (16 * 1024 * 1024)
struct RLiveStacks {
    ucontext_t caller, context;
#ifdef LIVE_TSAN
    void *caller_fiber, *fiber;
#elif defined(LIVE_ASAN)
    void *caller_fake, *fake;
    const void *caller_bottom;
    size_t caller_size;
#endif
    void *mapping;
    size_t length;
    RLiveJob *job;
    int worker_index, protect_size;
    bool started;
    char error[RT_ERROR_SIZE];
    /* Keep large buffers out of libR's static TLS block so an embedding
       host can dlopen it. A parked evaluation keeps its own buffers. */
    struct RLiveBuffers buffers;
    R_bcstack_t bytecode[R_BCNODESTACKSIZE];
    SEXP protect[];
};
static R_FAST_THREAD_LOCAL RLiveStacks *active_stacks;

attribute_hidden char *R_thread_path_buffer(void)
{
    return R_live ? R_live->buffers->path : NULL;
}

attribute_hidden RLiveStacks *R_live_new_stacks(int index)
{
    int capacity, limit = R_live_protect_size(&capacity);
    size_t page = sysconf(_SC_PAGESIZE);
    size_t length = page + LIVE_STACK_SIZE + sizeof(RLiveStacks)
        + capacity * sizeof(SEXP);
    char *base = mmap(NULL, length, PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    if (base == MAP_FAILED) return NULL;
    char *guard = R_CStackDir == 1 ? base : base + LIVE_STACK_SIZE;
    if (mprotect(guard, page, PROT_NONE)) {
        munmap(base, length);
        return NULL;
    }
    RLiveStacks *s = (RLiveStacks *)(base + page + LIVE_STACK_SIZE);
    s->mapping = base;
    s->length = length;
    s->worker_index = index;
    s->protect_size = limit;
    s->buffers.bind.defaultSize = s->buffers.paste.defaultSize =
        s->buffers.character.defaultSize = s->buffers.string.defaultSize = MAXELTSIZE;
    return s;
}

attribute_hidden void R_live_free_stacks(RLiveStacks *stacks)
{
#ifdef LIVE_TSAN
    if (stacks->started) __tsan_destroy_fiber(stacks->fiber);
#endif
    munmap(stacks->mapping, stacks->length);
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
    c->start = R_CStackDir == 1 ? (uintptr_t)stacks : (uintptr_t)stacks->mapping;
    c->cstack = LIVE_STACK_SIZE - LIVE_STACK_SIZE / 10;
    c->stack_size = stacks->protect_size;
    c->stack = stacks->protect;
    c->bcbase = stacks->bytecode;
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
    if (job->map) {
        /* The internal map call supplies a vector and function as
           evaluated values. Bind them in a private frame, keeping the
           shared argument list intact for the other runners. */
        SEXP extra = PROTECT(CONS(job->dots, R_NilValue));
        SET_TAG(extra, R_DotsSymbol);
        R_live_checkpoint(NULL);
        SEXP value = applyClosure(call, CAR(call), CDR(call),
                                  R_GlobalEnv, extra, FALSE);
        UNPROTECT(1);
        return value;
    }
    SEXP args = PROTECT(allocList(length(CDR(call))));
    SEXP p = args;
    for (SEXP a = CDR(call); a != R_NilValue; a = CDR(a), p = CDR(p)) {
        SEXP x = a == CDR(call) && job->parent_box ?
            VECTOR_ELT(job->parent_box, 0) : CAR(a);
        SETCAR(p, R_mkEVPROMISE(x, x));
        SET_TAG(p, TAG(a));
    }
    R_live_checkpoint(NULL);
    SEXP value;
    if (TYPEOF(CAR(call)) == CLOSXP)
        value = applyClosure(call, CAR(call), args, R_GlobalEnv, R_NilValue, TRUE);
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

static void run_job(RLiveJob *job, RLiveStacks *stacks)
{
    job->message = stacks->error;
    job->capacity = sizeof(stacks->error);
    struct RLiveBuffers *buffers = &stacks->buffers;
    buffers->last_error[0] = '\0';
    R_PrintData printing = {0};
    RLiveInterpreter interpreter = {
        .job = job, .map = job->map, .printing = &printing,
        .decimal = job->outdec, .buffers = buffers
    };
    job->interpreter = R_live = &interpreter;
    RLiveStreams streams = { .seed = job->seed, .index = 1 };
    R_live_streams = &streams;
    evaluate_job(job, stacks);
    R_FreeStringBuffer(&buffers->bind);
    R_FreeStringBuffer(&buffers->paste);
    R_FreeStringBuffer(&buffers->character);
    R_live_end_streams(&streams);
    R_FreeStringBuffer(&buffers->string);
    invalidate_cached_recodings();
    R_thread_native_parent = NULL;
    /* Retire allocations even after a nonlocal exit or cancellation. */
    if (job->heap) R_live_finish_job(job);
    job->interpreter = NULL;
}

static void clear_interpreter(void)
{
    R_live = NULL;
    R_live_heap = NULL;
    R_live_streams = NULL;
    R_thread_native_parent = NULL;
}

/* A parked job retains its interpreter and error targets on this stack.
   A completed job returns to the same loop for reuse with a fresh state. */
attribute_hidden void R_live_suspend(void)
{
    RLiveStacks *s = active_stacks;
    RLiveInterpreter *c = R_live;
    RLiveStreams *streams = R_live_streams;
    R_thread_native_scope *native = R_thread_native_parent;
    int saved_errno = errno;
#ifdef LIVE_TSAN
    __tsan_switch_to_fiber(s->caller_fiber, 0);
#elif defined(LIVE_ASAN)
    /* Retain the fake stack only if this evaluation can resume. */
    if (!c) s->fake = NULL;
    __sanitizer_start_switch_fiber(c ? &s->fake : NULL,
                                   s->caller_bottom, s->caller_size);
#endif
    if (swapcontext(&s->context, &s->caller)) abort();
#ifdef LIVE_ASAN
    __sanitizer_finish_switch_fiber(s->fake, &s->caller_bottom, &s->caller_size);
#endif
    if (c) {
        R_live = c;
        R_live_heap = c->heap;
        R_live_streams = streams;
        R_thread_native_parent = native;
        errno = saved_errno;
    }
}

static void run_stacks(void)
{
    RLiveStacks *s = active_stacks;
#ifdef LIVE_ASAN
    __sanitizer_finish_switch_fiber(NULL, &s->caller_bottom, &s->caller_size);
#endif
    for (;;) {
        run_job(s->job, s);
        clear_interpreter();
        RLiveJob *completed = s->job;
        s->job = NULL;
        s->job = R_thread_next_job(completed);
        if (!s->job) R_live_suspend();
    }
}

/* Initialize here so the execution context inherits its worker's
   signal mask. Never transfer a saved R jump target to another worker. */
static void start_stacks(RLiveStacks *s)
{
    if (getcontext(&s->context)) abort();
    s->context.uc_stack.ss_sp = R_CStackDir == 1 ?
        (char *)s - LIVE_STACK_SIZE : s->mapping;
    s->context.uc_stack.ss_size = LIVE_STACK_SIZE;
    s->context.uc_stack.ss_flags = 0;
    s->context.uc_link = NULL;
    makecontext(&s->context, run_stacks, 0);
#ifdef LIVE_TSAN
    /* Keep the sanitizer's recorded frames with their native stack. */
    s->fiber = __tsan_create_fiber(0);
#endif
    s->started = true;
}

attribute_hidden RLiveJob *R_live_execute(RLiveJob *job, RLiveStacks *s)
{
    if (!s->started) start_stacks(s);
    s->job = job;
    active_stacks = s;
#ifdef LIVE_TSAN
    s->caller_fiber = __tsan_get_current_fiber();
    __tsan_switch_to_fiber(s->fiber, 0);
#elif defined(LIVE_ASAN)
    __sanitizer_start_switch_fiber(&s->caller_fake,
                                   s->context.uc_stack.ss_sp, LIVE_STACK_SIZE);
#endif
    if (swapcontext(&s->caller, &s->context)) abort();
#ifdef LIVE_ASAN
    __sanitizer_finish_switch_fiber(s->caller_fake, NULL, NULL);
#endif
    /* The original job may already have been published and freed. */
    active_stacks = NULL;
    clear_interpreter();
    RLiveJob *parked = s->job;
    s->job = NULL;
    return parked;
}
#endif
