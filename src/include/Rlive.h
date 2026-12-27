/* Internal state for a worker using the session's object space. */
#ifndef R_LIVE_H
#define R_LIVE_H

#include <stdint.h>
#include <setjmp.h>
#include <stdarg.h>

typedef struct RLiveHeap RLiveHeap;
typedef struct RLiveJob RLiveJob;
typedef struct RLiveInterpreter {
    SEXP *stack;
    int stack_top, stack_size;
    RLiveHeap *heap;
    RLiveJob *job;
    struct RLiveMap *map; /* consumed by the outermost threadLapply */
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
    int force_wait, force_gap;
    int in_error, immediate_warning, no_break_warning;
    char (*last_error)[R_ERROR_BUFFER_SIZE + 1];
    Rboolean inhibit_release;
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
/* A worker can switch from its own allocation area to the session's
   cursor under exclusive access. The evaluation stacks stay put. */
extern attribute_hidden _Thread_local RLiveHeap *R_live_heap
    __attribute__((tls_model("initial-exec")));

/* Select the calling interpreter's storage, including for compiled
   extensions entering through the standard libR symbols. Taking the
   address keeps these lvalues and preserves the session's data ABI. */
#define R_EXEC_STATE(name, field) (*(R_running_worker() ? &R_live->field : &name))

/* A page can hold results from earlier jobs alongside the current
   allocation range. The header indexes its private slots. Retiring a
   range clears the page's bits together, without visiting its objects. */
#define LIVE_PAGE_SIZE 8192
#define LIVE_PAGE_DATA 8000
#define LIVE_PAGE_WORDS 3
#define LIVE_LARGE 1
#define LIVE_LARGE_PINNED 2
#define LIVE_SLOT_BASE 3
enum { LIVE_PAGE_SHARED, LIVE_PAGE_PRIVATE, LIVE_PAGE_MIXED };
typedef struct RLocalPage {
    uint64_t owned[LIVE_PAGE_WORDS];
    uint64_t pins[LIVE_PAGE_WORDS];
    struct RLocalPage *next;
    struct RLiveYoung *young;
    int node_size;
    unsigned char mode;
} RLocalPage;

extern R_INLINE __attribute__((gnu_inline, always_inline))
RLocalPage *R_live_page(void *node)
{
    uintptr_t page = (uintptr_t)node & ~(uintptr_t)(LIVE_PAGE_SIZE - 1);
    return (RLocalPage *)(page + LIVE_PAGE_DATA);
}

#ifndef TESTING_WRITE_BARRIER
# define R_LIVE_PRIVATE(x) R_live_owned(x)
#else
attribute_hidden bool R_LIVE_PRIVATE(SEXP);
#endif
#define R_LIVE_FOREIGN(x) (!R_LIVE_PRIVATE(x))

#define R_borrowed(x) (R_private_heap() && R_LIVE_FOREIGN(x))

attribute_hidden void R_live_error(SEXP, const char *, va_list) __attribute__((noreturn));
attribute_hidden void R_live_warning(SEXP, const char *, va_list);

#endif
