/* Internal state for a worker using the session's object space. */
#ifndef R_LIVE_H
#define R_LIVE_H

#include <stdint.h>
#include <setjmp.h>

typedef struct RLiveHeap RLiveHeap;
typedef struct RLiveContext RLiveContext;
typedef struct RLiveJob RLiveJob;
typedef struct {
    SEXP *stack;
    int stack_top, stack_size;
    RLiveContext *context;
    RLiveHeap *heap;
    RLiveJob *job;
    jmp_buf escape;
} RLiveInterpreter;

#ifdef R_LIVE_HEAP
/* Only the worker evaluator uses these indirections. The session and
   existing extensions continue using the ordinary exported data. */
extern attribute_hidden _Thread_local RLiveInterpreter *R_live
    __attribute__((tls_model("initial-exec")));
#define R_LIVE_VAR(name, field) (R_live->field)
#define R_LIVE_FOREIGN(x) (!R_live_owns(x))
attribute_hidden int R_live_owns(SEXP);
#endif

#endif
