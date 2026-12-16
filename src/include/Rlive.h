/* Internal state for a worker using the session's object space. */
#ifndef R_LIVE_H
#define R_LIVE_H

#include <stdint.h>
#include <setjmp.h>
#include <stdarg.h>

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

/* Exported R API functions use the current worker's implementations
   when a registered extension calls back into libR. Ordinary evaluator
   calls to inline functions remain local to their own build. */
typedef struct {
    SEXP (*push)(SEXP);
    void (*pop)(int);
    SEXP (*allocate)(SEXPTYPE, R_xlen_t);
    SEXP (*real_scalar)(double);
    int (*as_integer)(SEXP);
    Rboolean (*is_numeric)(SEXP);
    SEXP (*coerce)(SEXP, SEXPTYPE);
    void (*copy_attributes)(SEXP, SEXP);
    R_xlen_t (*size)(SEXP);
    const double *(*read_real)(SEXP);
    double *(*write_real)(SEXP);
    SEXP (*set_element)(SEXP, R_xlen_t, SEXP);
    void (*raise_error)(SEXP, const char *, va_list) __attribute__((noreturn));
    void (*raise_warning)(SEXP, const char *, va_list);
    void (*interrupt)(void);
} RLiveAPI;
extern attribute_hidden const RLiveAPI R_live_api;
extern attribute_hidden _Thread_local RLiveInterpreter *R_live
    __attribute__((tls_model("initial-exec")));

#ifdef R_LIVE_HEAP
attribute_hidden void R_live_error(SEXP, const char *, va_list) __attribute__((noreturn));
attribute_hidden void R_live_warning(SEXP, const char *, va_list);
#define R_LIVE_VAR(name, field) (R_live->field)
#define R_LIVE_FOREIGN(x) (!R_live_owns(x))
attribute_hidden int R_live_owns(SEXP);
#endif

#endif
