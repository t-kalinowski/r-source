/* Included by Defn.h after the declarations of the main interpreter's
   state. No changes to the public declarations or to SEXPREC or RCNTXT. */
#ifndef R_LIVE_CONTEXT_H
#define R_LIVE_CONTEXT_H

#include <stdarg.h>
#include <stdatomic.h>

/* Word zero is nonzero for automatic reservations. Each invocation
   starts at its own stream and creates the generator on first use. */
typedef struct {
    unsigned int word[6];
    int kind; /* generator for an explicit set.seed() */
} RLiveSeed;
typedef struct RLiveStreams {
    RLiveSeed seed;
    R_xlen_t index;
    SEXP dots; /* supplied promises use the caller's generator */
    bool session_rng;
    struct RLiveRNG *rng, *storage;
    struct RLiveStreams *previous;
} RLiveStreams;

static R_INLINE bool R_live_map_dot(SEXP dots, SEXP promise)
{
    for (SEXP p = dots; p != R_MissingArg && p != R_NilValue; p = CDR(p))
        if (CAR(p) == promise) return true;
    return false;
}

extern attribute_hidden _Thread_local RLiveStreams *R_live_streams
    __attribute__((tls_model("initial-exec")));
attribute_hidden RLiveSeed R_live_reserve_rng(void);
attribute_hidden void R_live_end_streams(void *);
attribute_hidden void R_live_check_native_rng(void);

/* Workers claim one input at a time. The cursor can outlive the call
   until cancellation reaches every admitted runner. */
typedef struct RLiveMap {
    _Atomic R_xlen_t next;
    SEXP answer;
} RLiveMap;

attribute_hidden void R_live_map_start(RLiveMap *, SEXP);
attribute_hidden void R_live_map_store(RLiveMap *, R_xlen_t, SEXP);
attribute_hidden void R_live_map_finish(RLiveMap *);
attribute_hidden void R_live_mark_map(RLiveMap *, SEXP *);
attribute_hidden void R_live_mark_argument(SEXP, SEXP, SEXP *);

typedef struct RTTask RTTask;
/* A child that reaches a map's supplied promises can suspend until
   the session or worker that called the map evaluates them. */
typedef struct RLiveArguments {
    struct RLiveArguments *next, **previous;
    RTTask *owner;
    /* Promise evaluations already active at map entry. */
    struct RPRSTACK *pending;
    struct RTLocalArgument *forcing;
    SEXP dots;
    RLiveStreams *streams;
} RLiveArguments;
attribute_hidden void R_live_open_arguments(RLiveArguments *, SEXP);
attribute_hidden void R_live_close_arguments(RLiveArguments *);
attribute_hidden SEXP R_live_argument_binding(SEXP);
attribute_hidden SEXP R_live_exclusive_argument(SEXP);

/* Borrowed vector views use a table of object identities. The table
   has power-of-two capacity and is at most half full. */
static R_INLINE size_t R_live_slot(SEXP *table, size_t n, SEXP x, SEXP empty)
{
    uintptr_t key = (uintptr_t)x >> 4;
    size_t i = (key ^ (key >> 12)) & (n - 1);
    while (table[i] != empty && table[i] != x)
        i = (i + 1) & (n - 1);
    return i;
}

attribute_hidden int R_live_event_count(SEXP);
attribute_hidden void R_live_check_altrep(SEXP);
attribute_hidden SEXP R_thread_vector_data(SEXP, SEXP *);

typedef enum {
    /* Requests that R_live_try_read can satisfy on a worker. */
    LIVE_FRAME, LIVE_VALUE, LIVE_FUNCTION, LIVE_PROMISE,
    LIVE_INSTALL, LIVE_STRING, LIVE_WAIT,
    LIVE_STORAGE, LIVE_PARENT, LIVE_ATTRIBUTE,
    LIVE_FRAME_SIZE, LIVE_FRAME_NAMES, LIVE_FRAME_VALUES, LIVE_MGET,
    LIVE_S4, LIVE_EXISTS,
    LIVE_ENV_LOCKED, LIVE_BINDING_LOCKED, LIVE_BINDING_ACTIVE,
    LIVE_BINDING_INFO, LIVE_PROMISE_INFO,
    LIVE_OPTION, LIVE_ATTRIBUTE_CELLS,
    LIVE_LAST_READ = LIVE_ATTRIBUTE_CELLS,

    LIVE_DOTS, LIVE_MISSING, LIVE_SUBSTITUTE, LIVE_SAME_POINTER, LIVE_COLLATION,
    LIVE_COMPARE_LANGUAGE, LIVE_DEPARSE_OP, LIVE_CHECK_COLON, LIVE_LAPACK,
    LIVE_DEFINE, LIVE_SET,
    LIVE_REMOVE, LIVE_PROMISE_RESULT, LIVE_OPTIONS, LIVE_EXCLUSIVE, LIVE_NAMESPACE,
    LIVE_HOST_CALL, LIVE_FORCE, LIVE_PRESERVE, LIVE_RELEASE,
    LIVE_NAMED_CLOSURE, LIVE_SUBMIT, LIVE_GC, LIVE_ARGUMENT_ERROR,
    LIVE_MISSING_ARGUMENT, LIVE_PROMISE_BEGIN, LIVE_ARGUMENT_RESULT,
    LIVE_CALLER_ARGUMENT, LIVE_SHARE_ERROR
} RLiveLookup;

/* One binding location per slot. Only the session traces the cache. */
#define R_GLOBAL_CACHE_SIZE 16384
extern attribute_hidden _Atomic(SEXP) R_GlobalCache[R_GLOBAL_CACHE_SIZE];

static R_INLINE _Atomic(SEXP) *R_global_cache_slot(SEXP symbol)
{
    uintptr_t key = (uintptr_t) symbol >> 3;
    return &R_GlobalCache[(key ^ (key >> 16)) & (R_GLOBAL_CACHE_SIZE - 1)];
}

/* The location identifies its own key, so even a simultaneous
   replacement by another reader can only turn a hit into a miss. */
static R_INLINE SEXP R_GetGlobalCacheLoc(SEXP symbol)
{
    SEXP loc = atomic_load_explicit(R_global_cache_slot(symbol), memory_order_relaxed);
    if (loc == symbol || (loc && TYPEOF(loc) == LISTSXP && TAG(loc) == symbol))
        return loc;
    return R_UnboundValue;
}

/* Pending futures and maps. A map counts once, even while its
   warning handler runs without an active interpreter. */
extern attribute_hidden int R_live_jobs;
attribute_hidden void R_live_close_reads(void);
attribute_hidden void R_live_open_reads(void);
attribute_hidden void R_live_start_write(void);
attribute_hidden void R_live_finish_write(void);
attribute_hidden bool R_live_start_promise_write(SEXP);
attribute_hidden void R_live_finish_promise_write(bool);
attribute_hidden bool R_live_watch_promise(RLiveJob *, SEXP);
attribute_hidden void R_live_leave_promise(RLiveJob *);
attribute_hidden int R_thread_host_wait(void (*)(void *), void *);
attribute_hidden int R_live_dll_busy(DllInfo *);
attribute_hidden SEXP R_live_native_policy(void);
attribute_hidden void R_live_retain_dll(RLiveJob *, DllInfo *);
attribute_hidden void R_live_lapack(RLiveJob *);
attribute_hidden bool R_live_permanent_primitive(SEXP);
attribute_hidden SEXP R_live_search_binding(RLiveJob *, SEXP, SEXP, RLiveLookup);
attribute_hidden int R_live_try_read(RLiveJob *);
attribute_hidden SEXP R_live_find_symbol(const char *);
attribute_hidden SEXP R_live_new_string(R_len_t);
attribute_hidden SEXP R_live_immediate(SEXP);
#ifdef USE_RINTERNALS
# define R_live_hash_count() (&STDVEC_TRUELENGTH(R_StringHash))
/* Initialization before publication need not exclude existing readers. */
# define R_live_init_object(x) ((x)->sxpinfo.obj = 1)
# define R_live_init_symbol(x, v) do { SYMVALUE(x) = (v); INCREMENT_REFCNT(v); } while (0)
#else
attribute_hidden R_xlen_t *R_live_hash_count(void);
attribute_hidden void R_live_init_object(SEXP);
attribute_hidden void R_live_init_symbol(SEXP, SEXP);
#endif
attribute_hidden void R_live_stage_group(RLiveJob *, SEXP);
attribute_hidden void R_live_adopt_pending(RLiveJob *);
attribute_hidden SEXP R_live_find_tr_symbol(SEXP);
attribute_hidden SEXP R_live_option(SEXP);
attribute_hidden SEXP R_live_thread_option(SEXP);
attribute_hidden void R_live_clear_thread_options(void);
attribute_hidden bool R_live_share(RLiveJob *);

/* Each completed allocation range contributes one run per size class.
   The session links them before following any pointers into them. */
typedef struct {
    SEXP first, last;
    size_t count;
} RLiveRun;

typedef enum { LIVE_FITS, LIVE_NODE_LIMIT, LIVE_VECTOR_LIMIT } RLiveLimit;
typedef struct RLiveAnswer {
    struct RLiveAnswer *next;
    RTTask *task;
    RLiveMap *map;
    SEXP value;
    size_t nodes, vectors;
} RLiveAnswer;

struct RLiveJob {
    RTTask *task;
    RLiveSeed seed; /* copied to the interpreter on entry, then used for child reservations */
    SEXP call, box, result, parent_box, dots, forcing;
    Rboolean visible, failed, has_warnings;
    RLiveHeap *heap;
    RLiveInterpreter *interpreter; /* inspect only while parked */
    RLiveInterpreter *suspended; /* session roots during exclusive execution */
    struct RLiveHostCall *host_call;
    SEXP native_policy;
    size_t host_calls;
    _Atomic bool promoted; /* session heap for the rest of this invocation */
    SEXP pending_nodes; /* awaiting the session's generation lists */
    union {
        RLiveRun result_nodes[8]; /* indexed by R's three-bit node class */
        /* After adoption a collection at the heap limit can measure
           what keeping this unpublished answer would cost. */
        RLiveAnswer answer;
    };
    size_t result_vectors;
    SEXP preserved; /* private native roots until publication */
    /* thread_info() may sample these while the worker is running. */
    _Atomic size_t lookups, native_calls;
    size_t collections, new_pages, vector_reuses, bytecode;
    size_t requests, session_requests, timed_requests, peak_heap_bytes;
    double first_request_seconds, request_seconds, collection_seconds;
    DllInfo **libraries; /* membership and lifetime managed by the session */
    size_t library_count;
    CCODE lapack;
    char *message;
    size_t capacity;
    int expressions;
    RLiveMap *map;
    R_xlen_t map_first;
    Rboolean partial_args, partial_dollar, partial_attr;
    MATPROD_TYPE matprod;
    int pcre_limit;
    char outdec[11];

    /* One outstanding request. For assignment the session takes ownership
       of the value while the worker is parked. */
    RLiveLookup mode;
    SEXP env, symbol, value; /* for LIVE_SAME_POINTER both keys are handles */
    R_BindingType_t binding_type;
    const char *text;
    int length;
    cetype_t encoding;
    const char *failure;
    struct RLiveJob *next;
    atomic_int pending;
};

/* A job has one producer at a time (the worker or the session while it
   is parked). Sampling progress needs no atomic read-modify-write. */
static R_INLINE void R_live_count_lookup(RLiveJob *job)
{
    size_t n = atomic_load_explicit(&job->lookups, memory_order_relaxed);
    atomic_store_explicit(&job->lookups, n + 1, memory_order_relaxed);
}

/* Called only while the worker can read the session's tables. When both
   the starting environment and the function have permanent roots, a
   hit needs only the current value. The first miss follows the ordinary
   search and publishes the location for all interpreters. */
static R_INLINE SEXP R_live_read_binding(RLiveJob *job, SEXP env, SEXP symbol,
                                        RLiveLookup mode)
{
    if (mode == LIVE_FUNCTION &&
        (env == R_BaseEnv || env == R_BaseNamespace ||
         (env == R_GlobalEnv && R_GetGlobalCacheLoc(symbol) == symbol)) &&
        !IS_ACTIVE_BINDING(symbol)) {
        SEXP value = SYMVALUE(symbol);
        if (isPrimitive(value) && R_live_permanent_primitive(value)) {
            R_live_count_lookup(job);
            return value;
        }
    }
    return R_live_search_binding(job, env, symbol, mode);
}

attribute_hidden void *R_live_track(void *, void (*)(void *));
attribute_hidden void R_live_untrack(const void *);
attribute_hidden void R_live_unwind(struct RCNTXT *);

/* Track temporary allocations made by R itself during a nonlocal exit.
   Extensions own their R_Calloc storage until they call R_Free. */
attribute_hidden void *R_live_calloc(size_t, size_t);
attribute_hidden void *R_live_realloc(void *, size_t);
attribute_hidden void R_live_free(void *);
#define R_chk_calloc R_live_calloc
#define R_chk_realloc R_live_realloc
#define R_chk_free R_live_free

#define R_PPStackSize R_EXEC_STATE(R_PPStackSize, stack_size)
#define R_PPStackTop R_EXEC_STATE(R_PPStackTop, stack_top)
#define R_PPStack R_EXEC_STATE(R_PPStack, stack)

#define R_GlobalContext R_EXEC_STATE(R_GlobalContext, global)
#define R_ToplevelContext R_EXEC_STATE(R_ToplevelContext, toplevel)
#define R_SessionContext R_EXEC_STATE(R_SessionContext, session)
#define R_ExitContext R_EXEC_STATE(R_ExitContext, exit)
#define R_PendingPromises R_EXEC_STATE(R_PendingPromises, pending)
#define R_EvalDepth R_EXEC_STATE(R_EvalDepth, depth)
#define R_Expressions R_EXEC_STATE(R_Expressions, limit)
#define R_Expressions_keep R_EXEC_STATE(R_Expressions_keep, keep)
#define R_CurrentExpr R_EXEC_STATE(R_CurrentExpr, current)
#define R_Srcref R_EXEC_STATE(R_Srcref, source)
#define R_ReturnedValue R_EXEC_STATE(R_ReturnedValue, returned)
#define R_HandlerStack R_EXEC_STATE(R_HandlerStack, handlers)
#define R_RestartStack R_EXEC_STATE(R_RestartStack, restarts)
#define R_Visible R_EXEC_STATE(R_Visible, visible)
#define R_GCEnabled R_EXEC_STATE(R_GCEnabled, gc_enabled)
#define R_in_gc R_EXEC_STATE(R_in_gc, in_gc)
#define R_interrupts_suspended R_EXEC_STATE(R_interrupts_suspended, suspended)
#define R_CStackLimit R_EXEC_STATE(R_CStackLimit, cstack)
#define R_OldCStackLimit R_EXEC_STATE(R_OldCStackLimit, oldlimit)
#define R_CStackStart R_EXEC_STATE(R_CStackStart, start)
#define R_BCIntActive R_EXEC_STATE(R_BCIntActive, bcactive)
#define R_BCNodeStackBase R_EXEC_STATE(R_BCNodeStackBase, bcbase)
#define R_BCNodeStackTop R_EXEC_STATE(R_BCNodeStackTop, bctop)
#define R_BCNodeStackEnd R_EXEC_STATE(R_BCNodeStackEnd, bcend)
#define R_BCProtTop R_EXEC_STATE(R_BCProtTop, bcprotect)
#define R_BCFrame R_EXEC_STATE(R_BCFrame, bcframe)
#define R_BCbody R_EXEC_STATE(R_BCbody, bcbody)
#define R_BCpc R_EXEC_STATE(R_BCpc, bcpc)
#define R_jit_enabled R_EXEC_STATE(R_jit_enabled, jit)

/* As with the expression limit, evaluator switches belong to a call.
   Explicit getOption() requests still consult the session. */
#define R_warn_partial_match_args R_EXEC_STATE(R_warn_partial_match_args, job->partial_args)
#define R_warn_partial_match_dollar R_EXEC_STATE(R_warn_partial_match_dollar, job->partial_dollar)
#define R_warn_partial_match_attr R_EXEC_STATE(R_warn_partial_match_attr, job->partial_attr)
#define R_Matprod R_EXEC_STATE(R_Matprod, job->matprod)
#define OutDec R_EXEC_STATE(OutDec, decimal)
#define R_BrowseLines R_EXEC_STATE(R_BrowseLines, browse)

attribute_hidden int R_live_ddval(SEXP);
#ifdef USE_RINTERNALS
/* The debugger belongs to the session. In particular, the session writes
   the debug flag on its calling frame at the end of every loop. */
#undef RDEBUG
#undef RSTEP
#undef RTRACE
#undef SET_RDEBUG
#undef SET_RSTEP
#undef SET_RTRACE
#define RDEBUG(x) (!R_running_worker() && (x)->sxpinfo.debug)
#define RSTEP(x) (!R_running_worker() && (x)->sxpinfo.spare)
#define RTRACE(x) (!R_running_worker() && (x)->sxpinfo.trace)
#define SET_RDEBUG(x, v) do { if (!R_running_worker()) (x)->sxpinfo.debug = (v); } while (0)
#define SET_RSTEP(x, v) do { if (!R_running_worker()) (x)->sxpinfo.spare = (v); } while (0)
#define SET_RTRACE(x, v) do { if (!R_running_worker()) (x)->sxpinfo.trace = (v); } while (0)

/* The session can change flags in a symbol's gp field. Private workers
   search all local frames. After promotion, the parser and evaluator
   have exclusive access and can inspect the ordinary symbol flags. */
#undef IS_SPECIAL_SYMBOL
#undef DDVAL
#define IS_SPECIAL_SYMBOL(x) (!R_private_heap() && ((x)->sxpinfo.gp & SPECIAL_SYMBOL_MASK))
#define DDVAL(x) (R_running_worker() \
                  ? (CHAR(PRINTNAME(x))[0] == '.' && R_live_ddval(PRINTNAME(x))) \
                  : ((x)->sxpinfo.gp & DDVAL_MASK))
#endif

#undef PRIMFUN
extern attribute_hidden CCODE R_live_dispatch[];
#define PRIMFUN(x) (R_running_worker() ? R_live_dispatch[PRIMOFFSET(x)] \
                                      : R_FunTab[PRIMOFFSET(x)].cfun)
attribute_hidden SEXP R_live_radixsort(SEXP, SEXP, SEXP, SEXP);

attribute_hidden RLiveHeap *R_live_begin_job(int);
attribute_hidden RLiveLimit R_live_adopt(RLiveJob *);
attribute_hidden bool R_live_promote(RLiveJob *, RLiveInterpreter *);
attribute_hidden void R_live_publish_preserved(RLiveJob *);
attribute_hidden void R_live_exclusive(void);
attribute_hidden SEXP R_live_host_call(SEXP (*)(void *), void *);
attribute_hidden SEXP R_live_host_native(SEXP (*)(void *), void *);
static R_INLINE bool R_live_on_host(void)
{
    return R_live->job->host_call != NULL;
}
attribute_hidden void R_live_mark_job(RLiveJob *, SEXP *, bool);
attribute_hidden void R_live_pin_result(SEXP);
attribute_hidden void R_live_prepare_gc(void);
attribute_hidden void R_live_reject_answer(RTTask *, RLiveLimit);
attribute_hidden void R_live_limit_message(char *, RLiveLimit);
attribute_hidden void R_live_signal_limit(RLiveLimit);
attribute_hidden RLiveAnswer *R_live_visit_roots(SEXP *, bool, bool);
attribute_hidden void R_live_init_evaluator(void);
attribute_hidden void R_live_init_bytecode(void);
attribute_hidden void R_live_collect(void);
attribute_hidden void R_live_finish_job(RLiveJob *);
attribute_hidden void R_live_retired_usage(RLiveJob *, size_t *, size_t *);
attribute_hidden void R_live_refresh_gc_budget(void);
attribute_hidden void R_live_set_gc_budget(size_t, size_t);
attribute_hidden void R_live_collect_shared(void);
attribute_hidden bool R_live_shared_gc_due(void);
attribute_hidden bool R_live_defer_finalizers(void);
/* At an input boundary a runner can finish instead of parking. */
attribute_hidden bool R_live_checkpoint(RLiveMap *);
attribute_hidden void R_live_service(void);
typedef enum { LIVE_PAUSE_NATIVE, LIVE_PAUSE_GC, LIVE_PAUSE_MUTATION } RLivePause;
attribute_hidden double R_live_time(void);
attribute_hidden void R_live_pause(RLivePause);
attribute_hidden void R_live_resume(void);
attribute_hidden void R_live_request(RLiveJob *);
attribute_hidden void R_live_vfail(const char *, va_list) __attribute__((noreturn));
attribute_hidden SEXP R_live_lookup(SEXP, SEXP, RLiveLookup);
attribute_hidden SEXP R_live_new_view(SEXP, SEXP (*)(SEXP));
static R_INLINE SEXP R_live_vector_view(SEXP key, SEXP (*materialize)(SEXP))
{
    SEXP entries = R_live->vector_views;
    if (entries != R_NilValue) {
        size_t n = STDVEC_LENGTH(entries) / 2;
        SEXP *table = STDVEC_DATAPTR(entries);
        size_t i = R_live_slot(table, n, key, R_NilValue);
        if (table[i] == key) return table[n + i];
    }
    return R_live_new_view(key, materialize);
}
attribute_hidden SEXP R_live_string_state(SEXP);
attribute_hidden SEXP R_live_string_elt(SEXP, R_xlen_t);
attribute_hidden SEXP R_live_intern(const char *, int, cetype_t);
attribute_hidden void R_live_resolve(void *);
attribute_hidden SEXP R_thread_named_closure(SEXP, SEXP);
attribute_hidden SEXP R_live_submit(void *);
/* The native, bytecode and protection stacks stay at fixed addresses
   from first entry through unwind. Only the original worker resumes them. */
#define RT_ERROR_SIZE 4096
typedef struct RLiveStacks RLiveStacks;
attribute_hidden int R_live_protect_size(int *);
attribute_hidden RLiveStacks *R_live_new_stacks(int);
attribute_hidden void R_live_free_stacks(RLiveStacks *);
/* A stack can run several jobs before returning a suspended job or NULL. */
attribute_hidden RLiveJob *R_live_execute(RLiveJob *, RLiveStacks *);
attribute_hidden RLiveJob *R_thread_next_job(RLiveJob *);
attribute_hidden void R_live_suspend(void);
attribute_hidden int R_language_comparison(void);

static R_INLINE int live_reference(SEXP x)
{
    return TYPEOF(x) == ENVSXP || TYPEOF(x) == EXTPTRSXP || TYPEOF(x) == WEAKREFSXP;
}

/* The object bit shares the TYPEOF byte. A reference object keeps
   its identity across class changes, even when it has many readers. */
static R_INLINE void live_set_object(SEXP x, int value)
{
    if (!R_live && R_live_jobs && live_reference(x)) {
        if (OBJECT(x) == value) return;
        R_live_pause(LIVE_PAUSE_MUTATION);
        SET_OBJECT(x, value);
        R_live_resume();
    }
    else SET_OBJECT(x, value);
}
#undef SET_OBJECT
#define SET_OBJECT(x, v) live_set_object(x, v)

/* S4 shares gp with frame locks, binding caches and promise flags. */
static R_INLINE int live_s4(SEXP x)
{
    if (R_private_heap() &&
        (live_reference(x) || TYPEOF(x) == SYMSXP || TYPEOF(x) == PROMSXP) &&
        R_LIVE_FOREIGN(x))
        return R_live_lookup(x, R_NilValue, LIVE_S4) == R_TrueValue ? S4_OBJECT_MASK : 0;
    return IS_S4_OBJECT(x);
}
#undef IS_S4_OBJECT
#define IS_S4_OBJECT(x) live_s4(x)

/* Unlike a vector, a reference object keeps its identity when its
   attribute list is edited. Raw traversals (e.g. partial matching)
   need stable cells just as exact reads need a stable value. The
   allocator itself uses the field as an lvalue on its own nodes. */
#ifndef COMPILING_MEMORY_C
attribute_hidden SEXP R_live_attribute_cells(SEXP);
static R_HOT_INLINE SEXP live_attrib(SEXP x)
{
    if (R_private_heap() && live_reference(x) && R_LIVE_FOREIGN(x))
        return R_live_attribute_cells(x);
    return ATTRIB(x);
}
#undef ATTRIB
#define ATTRIB(x) live_attrib(x)

/* Only ordinary vectors carry the scalar bit. After IS_SCALAR there
   cannot be a reference object's mutable attribute list to inspect. */
#ifdef USE_RINTERNALS
#undef IS_SIMPLE_SCALAR
#define IS_SIMPLE_SCALAR(x, type) (IS_SCALAR(x, type) && (x)->attrib == R_NilValue)
#endif
#endif

#endif
