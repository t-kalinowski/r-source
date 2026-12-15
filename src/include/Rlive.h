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

/* One TLS slot. The main interpreter and existing extensions continue
   using the ordinary exported data symbols, including on embedded R. */
extern attribute_hidden _Thread_local RLiveInterpreter *R_live
    __attribute__((tls_model("initial-exec")));
#define R_LIVE_VAR(name, field) (*(R_live ? &R_live->field : &(name)))
#define R_LIVE_FOREIGN(x) (R_live && !R_live_owns(x))
attribute_hidden int R_live_owns(SEXP);

#endif
