/* Experimental isolated-interpreter thread support.
 *
 * This header is internal to R. Existing exported R data symbols retain
 * their upstream ABI; each isolated libR instance owns its own copy.
 */
#ifndef R_THREAD_INTERNAL_H
#define R_THREAD_INTERNAL_H

extern attribute_visible int R_thread_worker;
extern attribute_visible int R_thread_native_depth;
extern attribute_visible int R_thread_custom_connections;
extern attribute_visible size_t R_thread_custom_allocations;
extern attribute_visible int (*R_thread_cancelled)(void *);
extern attribute_visible void *R_thread_cancel_data;
extern attribute_visible void (*R_thread_main_native_barrier)(void);
extern attribute_visible void (*R_thread_completion_handler)(void *);
extern attribute_visible void (*R_thread_prepare_exit)(void);

attribute_visible void R_thread_check_primitive(SEXP);
attribute_visible void R_thread_check_cancel(void);
attribute_visible void R_thread_native_barrier(void);
attribute_visible void R_thread_set_worker(int, int (*)(void *), void *);
attribute_visible void R_thread_set_native_barrier(void (*)(void));
attribute_visible void R_thread_trust_finalizer(R_CFinalizer_t);
attribute_visible void R_thread_trust_altrep_class(SEXP);
void R_thread_run_polled_events(int);

/* The main callback is absent in worker libR instances. Do not reject
 * internal ALTREP methods or finalizers belonging to a worker heap. */
#define R_THREAD_MAIN_BARRIER() do { \
    if (R_thread_main_native_barrier) R_thread_main_native_barrier(); \
} while (0)

/* Track callbacks which may re-enter R while retaining writable native
 * pointers. New background submissions are prohibited inside this scope.
 * RCNTXT saves this depth so an R nonlocal exit restores it. */
typedef struct {
    int saved_depth;
    int active;
} R_thread_native_scope;

static R_INLINE void R_thread_enter_native(R_thread_native_scope *scope)
{
    scope->active = !R_thread_worker;
    if (!scope->active) return;
    R_THREAD_MAIN_BARRIER();
    scope->saved_depth = R_thread_native_depth;
    R_thread_native_depth++;
}

static R_INLINE void R_thread_leave_native(R_thread_native_scope *scope)
{
    if (scope->active) R_thread_native_depth = scope->saved_depth;
}

#endif
