/* Experimental isolated-interpreter thread support.
 *
 * This header is internal to R. Existing exported R data symbols retain
 * their upstream ABI; each isolated libR instance owns its own copy.
 */
#ifndef R_THREAD_INTERNAL_H
#define R_THREAD_INTERNAL_H

extern attribute_hidden int R_thread_worker;
struct RCNTXT;
#if defined(__linux__) && defined(__GLIBC__) && defined(HAVE_PTHREAD)
# define R_THREAD_LOCAL _Thread_local
#else
# define R_THREAD_LOCAL
#endif
extern attribute_hidden R_THREAD_LOCAL struct RCNTXT *R_thread_pointer_owner;
extern attribute_hidden int R_thread_custom_connections;
extern attribute_hidden size_t R_thread_custom_allocations;
extern attribute_hidden void (*R_thread_main_native_barrier)(void);
extern attribute_hidden void (*R_thread_completion_handler)(void *);
extern attribute_hidden void (*R_thread_prepare_exit)(void);

attribute_hidden void R_thread_check_cancel(void);
attribute_hidden void R_thread_eval_interrupt(struct RCNTXT *);
attribute_hidden int R_thread_width(void);
attribute_hidden void R_thread_reset_rng(void);
attribute_hidden void R_thread_reset_errors(void);
attribute_hidden void R_thread_reset_gc(void);
attribute_hidden void R_thread_native_barrier(void);
attribute_hidden void R_thread_trust_finalizer(R_CFinalizer_t);
attribute_hidden void R_thread_trust_altrep_class(SEXP);
void R_thread_run_polled_events(int);

/* The main callback is absent in worker libR instances. Do not reject
 * internal ALTREP methods or finalizers belonging to a worker heap. */
#define R_THREAD_MAIN_BARRIER() do { \
    if (R_thread_main_native_barrier) R_thread_main_native_barrier(); \
} while (0)

/* A native routine can re-enter R and invoke another native routine.
 * A jump past the inner call must leave the outer call intact. */
typedef struct R_thread_native_scope {
    struct RCNTXT *context;
    struct R_thread_native_scope *previous;
} R_thread_native_scope;
extern attribute_hidden R_THREAD_LOCAL R_thread_native_scope *R_thread_native_parent;

attribute_hidden void R_thread_enter_native(R_thread_native_scope *);

static R_INLINE void R_thread_leave_native(R_thread_native_scope *scope)
{
    if (R_thread_native_parent == scope) R_thread_native_parent = scope->previous;
}

#endif
