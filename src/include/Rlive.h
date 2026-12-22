/* Internal state for a worker using the session's object space. */
#ifndef R_LIVE_H
#define R_LIVE_H

#include <stdint.h>
#include <setjmp.h>
#include <stdarg.h>

typedef struct RLiveHeap RLiveHeap;
typedef struct RLiveJob RLiveJob;
typedef struct {
    SEXP *stack;
    int stack_top, stack_size;
    RLiveHeap *heap;
    RLiveJob *job;
    struct RLivePages *reserve;
    struct RCNTXT *global, *session, *exit;
    /* Qualify the lvalue selected by R_EXEC_STATE. Otherwise GCC can
       hoist a load of the session's top-level context out of a worker's
       frame walk, even as a session finalizer replaces that pointer. */
    struct RCNTXT *volatile toplevel;
    struct RPRSTACK *pending;
    struct R_bcstack *bcbase, *bctop, *bcend, *bcprotect, *bccommitted;
    struct R_bcFrame *bcframe;
    void *bcpc;
    SEXP bcbody, vector_views, current, returned, source, handlers, restarts, warnings, vstack;
    int depth, limit, keep, bcactive, gc_enabled, in_gc, jit;
    void *latin1, *utf8, *ucsmb, *ucsutf8, *latin1_wide, *utf8_wide;
    struct R_PrintData *printing;
    struct RLiveBuffers *buffers;
    struct RLiveResource *resources;
    char *decimal;
    int browse;
    uintptr_t start, cstack, oldlimit;
    Rboolean visible, suspended;
    bool warned_sequence;
    jmp_buf *escape; /* always on the currently executing C stack */
} RLiveInterpreter;

attribute_hidden void R_live_fail(const char *, ...) __attribute__((noreturn));
extern attribute_hidden _Thread_local RLiveInterpreter *R_live
    __attribute__((tls_model("initial-exec")));
/* A worker keeps its interpreter for the whole invocation. It can give
   up its private pages to continue on the session heap with exclusive
   access. In that case the C stack, protections and handlers stay put. */
extern attribute_hidden _Thread_local RLiveHeap *R_live_heap
    __attribute__((tls_model("initial-exec")));

/* Select the calling interpreter's storage, including for compiled
   extensions entering through the standard libR symbols. Taking the
   address keeps these lvalues and preserves the session's data ABI. */
#define R_EXEC_STATE(name, field) (*(R_running_worker() ? &R_live->field : &name))

/* A worker can reach only its own private objects and session objects.
   Publication clears this byte before any other worker can see the value.
   Load just this byte. Otherwise GCC can combine a test of TYPEOF and
   ownership into a single word load spanning the session's refcount. */
#ifndef TESTING_WRITE_BARRIER
# define R_LIVE_PRIVATE(x) __atomic_load_n(&(x)->sxpinfo.worker, __ATOMIC_RELAXED)
#else
attribute_hidden bool R_LIVE_PRIVATE(SEXP);
#endif
#define R_LIVE_FOREIGN(x) (!R_LIVE_PRIVATE(x))

#define R_borrowed(x) (R_private_heap() && R_LIVE_FOREIGN(x))

attribute_hidden void R_live_error(SEXP, const char *, va_list) __attribute__((noreturn));
attribute_hidden void R_live_warning(SEXP, const char *, va_list);

#endif
