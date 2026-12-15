/* Experimental isolated-interpreter thread support.
 *
 * This header is internal to R. Existing exported R data symbols retain
 * their upstream ABI; each isolated libR instance owns its own copy.
 */
#ifndef R_THREAD_INTERNAL_H
#define R_THREAD_INTERNAL_H

extern attribute_hidden int R_thread_worker;
extern attribute_hidden int R_thread_pointer_live;
extern attribute_hidden void *R_thread_native_parent;
extern attribute_hidden int R_thread_custom_connections;
extern attribute_hidden size_t R_thread_custom_allocations;
extern attribute_hidden void (*R_thread_main_native_barrier)(void);
extern attribute_hidden void (*R_thread_completion_handler)(void *);
extern attribute_hidden void (*R_thread_prepare_exit)(void);

attribute_hidden void R_thread_check_cancel(void);
attribute_hidden void R_thread_eval_interrupt(int);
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

/* Track the outer native call. A nested callback cannot publish any
 * borrowed storage until the outermost native caller has returned. */
typedef struct { int active; } R_thread_native_scope;

attribute_hidden void R_thread_enter_native(R_thread_native_scope *);

static R_INLINE void R_thread_leave_native(R_thread_native_scope *scope)
{
    if (scope->active) R_thread_native_parent = NULL;
}

#endif
