/* Experimental in-process interpreter bridge.  No SEXP is shared between
   interpreter instances.  This header is internal, not part of the C API. */
#ifndef R_THREADBRIDGE_H
#define R_THREADBRIDGE_H

#include <stddef.h>
#include <Rinternals.h>

typedef struct RTGraph RTGraph;
typedef void (*RTGraphRelease)(RTGraph *, void *);

RTGraph *R_thread_capture(SEXP expr, SEXP env, int shared);
void R_thread_restore_task(RTGraph *, SEXP *expr, SEXP *env);
RTGraph *R_thread_capture_value(SEXP value);
SEXP R_thread_restore_value(RTGraph *);
void R_thread_bridge_init(void);
void R_thread_init_calls(SEXP stats);
void R_thread_register_loaders(SEXP env);
SEXP R_thread_sequence_info(SEXP);
SEXP R_thread_make_sequence(int, SEXP);

/* Origin interpreter only, with all borrower evaluation quiescent.  Preserve
   completed-future snapshots before an unaudited native caller can mutate an
   original R vector through a raw pointer. */
void R_thread_detach_inputs(void);

/* Capture returns one reference.  Set the release callback before publishing
   the graph to another thread.  Retain/drop use atomics and no R API.  The
   final drop calls the callback, which must QUEUE release to the originating
   interpreter.  R_thread_graph_release must run there, at a safe point. */
void R_thread_graph_set_release(RTGraph *, RTGraphRelease, void *);
void R_thread_graph_retain(RTGraph *);
void R_thread_graph_drop(RTGraph *);
void R_thread_graph_release(RTGraph *);

/* C descriptor/copy bytes and borrowed atomic-vector bytes, respectively. */
size_t R_thread_graph_bytes(const RTGraph *);
size_t R_thread_graph_shared_bytes(const RTGraph *);

#endif
