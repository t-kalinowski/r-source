/* Experimental in-process interpreter bridge.  No SEXP is shared between
   interpreter instances.  This header is internal, not part of the C API. */
#ifndef R_THREADBRIDGE_H
#define R_THREADBRIDGE_H

#include <stddef.h>
#include <Rinternals.h>

typedef struct RTGraph RTGraph;
typedef struct RTTask RTTask;
typedef struct RTDependency RTDependency;

/* A map shares a single snapshot across tasks. The scheduler publishes
   each dependency's result once, before any reader can start. */
struct RTDependency {
    RTGraph *result;
    RTTask *parent;
    RTDependency *next;
};
RTTask *R_thread_future(SEXP);
SEXP R_thread_hold_results(RTDependency *);
#if defined(R_LIVE_HEAP) || defined(R_LIVE_OWNER)
attribute_hidden R_xlen_t R_live_wait_any(RLiveJob *, RTTask **, R_xlen_t);
attribute_hidden int R_live_event_count(SEXP);
#endif
RTDependency *R_thread_dependencies(RTGraph *);
RTTask *R_thread_captured_future(SEXP, SEXP *);

/* Every resource embeds its own queue entry. A last drop must work inside a
   finalizer, including when memory is scarce. Only the origin thread invokes
   destroy, which belongs to its private copy of libR and libc. */
typedef struct RTRelease RTRelease;
struct RTRelease {
    RTRelease *next;
    void *origin;
    void (*destroy)(RTRelease *);
};
typedef void (*RTEnqueue)(RTRelease *);

typedef struct { R_xlen_t offset, count; } RTSlice;
attribute_hidden SEXP R_thread_combine(SEXP, SEXP);
void R_thread_prepare_function(SEXP);
SEXP R_thread_prepare_expression(SEXP, SEXP);
RTGraph *R_thread_capture(SEXP expr, SEXP env, int shared, SEXP values);
void R_thread_restore_task(RTGraph *, RTSlice, SEXP *expr, SEXP *env);
RTGraph *R_thread_capture_value(SEXP value);
SEXP R_thread_restore_value(RTGraph *);
SEXP R_thread_begin_task(void);
size_t R_thread_end_task(void);
SEXP R_thread_export(SEXP, SEXP);
SEXP R_thread_method_scope(void);
void R_thread_bridge_init(RTEnqueue, void *);
void R_thread_init_calls(SEXP stats);
int R_thread_describe_call(SEXP value, const char **path, const char **name);
SEXP R_thread_import_call(const char *path, const char *name, int arity);
void R_thread_register_loaders(SEXP env);
void R_thread_freeze_bootstrap(void);
/* Frame locks cover bindings only. Bit 10 of an ENVSXP's gp field marks
   read-only attributes on worker bootstrap and captured environments.
   This flag is local and is never transferred through the graph. */
#define RT_READONLY_ENV (1 << 10)
static R_INLINE void R_thread_freeze_frame(SEXP env)
{
    R_LockEnvironment(env, TRUE);
    SET_ENVFLAGS(env, ENVFLAGS(env) | RT_READONLY_ENV);
}
SEXP R_thread_vector_data(SEXP, SEXP *);
SEXP R_thread_sequence_info(SEXP);
SEXP R_thread_make_sequence(int, SEXP);
SEXP R_thread_stable_elements(SEXP, R_xlen_t);

/* Origin interpreter only, with all borrower evaluation quiescent.  Preserve
   completed-future snapshots before an unaudited native caller can mutate an
   original R vector through a raw pointer. */
int R_thread_detach_inputs(void);
int R_thread_graph_borrows_main(const RTGraph *);

/* Only the scheduler takes and drops references to complete graphs.
   Restored vectors retain only their buffers. */
void R_thread_graph_retain(RTGraph *);
void R_thread_graph_drop(RTGraph *);
void R_thread_visit_roots(void (*visit)(SEXP, SEXP *), SEXP *);
size_t R_thread_pinned_bytes(void);
size_t R_thread_detached_bytes(void);
size_t R_thread_snapshot_bytes(void);

/* C descriptor/copy bytes and borrowed atomic-vector bytes, respectively. */
size_t R_thread_graph_bytes(const RTGraph *);
size_t R_thread_graph_shared_bytes(const RTGraph *);

#endif
