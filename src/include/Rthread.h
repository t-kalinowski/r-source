/* Internal native thread support. Public R data symbols retain their ABI. */
#ifndef R_THREAD_INTERNAL_H
#define R_THREAD_INTERNAL_H

#define RT_MAX_WORKERS 8

struct RCNTXT;
#ifdef R_NATIVE_THREADS
# define R_THREAD_LOCAL _Thread_local
/* As for R_live and R_live_heap, use fixed TLS offsets for state
   consulted on allocation, reference updates and interrupt checks. */
# define R_FAST_THREAD_LOCAL _Thread_local __attribute__((tls_model("initial-exec")))
#else
# define R_THREAD_LOCAL
# define R_FAST_THREAD_LOCAL
#endif
extern attribute_hidden int R_thread_custom_connections;
extern attribute_hidden size_t R_thread_custom_allocations;
extern attribute_hidden void (*R_thread_completion_handler)(void *);
extern attribute_hidden void (*R_thread_prepare_exit)(void);

attribute_hidden int R_thread_width(void);
attribute_hidden SEXP R_thread_map(SEXP, SEXP, SEXP, R_xlen_t, int);
#ifdef R_NATIVE_THREADS
attribute_hidden SEXP R_live_map_call(SEXP, SEXP, SEXP);
attribute_hidden char *R_thread_path_buffer(void);
attribute_hidden void R_thread_resize(void);
#endif
attribute_hidden void R_thread_select_wait(int);
attribute_hidden void R_thread_trust_finalizer(R_CFinalizer_t);
attribute_hidden void R_thread_trust_altrep_class(SEXP);
void R_thread_run_polled_events(int);
int R_thread_has_polled_events(void);

/* A native routine can re-enter R and invoke another native routine.
 * A jump past the inner call must leave the outer call intact. */
typedef struct R_thread_native_scope {
    struct RCNTXT *context;
    struct R_thread_native_scope *previous;
} R_thread_native_scope;
extern attribute_hidden R_FAST_THREAD_LOCAL R_thread_native_scope *R_thread_native_parent;
#ifdef R_NATIVE_THREADS
/* Outermost operation that may have an in-place write in progress. */
extern attribute_hidden struct RCNTXT *R_live_writer;
#endif

/* Concurrent native calls also need a scope. Their R callbacks may wait
   explicitly, but an interrupt check must not yield with a DLL lock held. */
static R_INLINE void R_thread_push_native(R_thread_native_scope *scope,
                                          struct RCNTXT *context)
{
    scope->context = context;
    scope->previous = R_thread_native_parent;
    R_thread_native_parent = scope;
}

attribute_hidden void R_thread_enter_native(R_thread_native_scope *);
attribute_hidden void R_thread_leave_native(R_thread_native_scope *);

#endif
