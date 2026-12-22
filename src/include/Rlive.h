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
    struct RLiveRNG *rng; /* active only after set.seed() in this invocation */
    struct RLivePages *reserve;
    struct RCNTXT *global, *toplevel, *session, *exit;
    struct RPRSTACK *pending;
    struct R_bcstack *bcbase, *bctop, *bcend, *bcprotect, *bccommitted;
    struct R_bcFrame *bcframe;
    void *bcpc;
    SEXP bcbody, translations, current, returned, source, handlers, restarts, warnings;
    int bccount, evalcount;
    int depth, limit, keep, bcactive, gc_enabled, in_gc, jit;
    void *latin1, *utf8, *ucsmb, *ucsutf8, *latin1_wide, *utf8_wide;
    struct R_PrintData *printing;
    struct RLiveEncoder *encoder;
    struct RLiveBuffers *buffers;
    struct RLiveRNG *rng_storage;
    struct RLiveResource *resources;
    char *decimal;
    int browse;
    uintptr_t start, cstack, oldlimit;
    Rboolean visible, suspended;
    bool warned_sequence;
    jmp_buf escape;
} RLiveInterpreter;

/* Exported R API functions use the current worker's implementations
   when a registered extension calls back into libR. Ordinary evaluator
   calls to inline functions remain local to their own build. */
typedef struct {
    SEXP (*evaluate)(SEXP, SEXP);
    SEXP (*get_var)(SEXP, SEXP, Rboolean);
    SEXP (*get_var_ex)(SEXP, SEXP, Rboolean, SEXP);
    Rboolean (*exists_in_frame)(SEXP, SEXP);
    void (*define_var)(SEXP, SEXP, SEXP);
    void (*set_var)(SEXP, SEXP, SEXP);
    void (*remove_var)(SEXP, SEXP);
    int (*references)(SEXP);
    SEXP (*allocate)(SEXPTYPE, R_xlen_t);
    char *(*scratch)(size_t, int);
    void *(*scratch_top)(void);
    void (*scratch_reset)(const void *);
    SEXP (*matrix)(SEXPTYPE, int, int);
    SEXP (*named)(SEXPTYPE, const char **);
    SEXP (*integer_scalar)(int);
    SEXP (*string_scalar)(SEXP);
    SEXP (*string)(const char *);
    SEXP (*intern)(const char *, int, cetype_t);
    SEXP (*intern_string)(SEXP);
    const char *(*native_string)(SEXP);
    const char *(*utf8_string)(SEXP);
    SEXP (*one_line)(SEXP, bool);
    SEXP (*real_scalar)(double);
    int (*as_integer)(SEXP);
    int (*as_logical)(SEXP);
    SEXP (*as_char)(SEXP);
    double (*as_real)(SEXP);
    bool (*as_bool)(SEXP);
    Rboolean (*is_numeric)(SEXP);
    Rboolean (*is_factor)(SEXP);
    Rboolean (*is_matrix)(SEXP);
    SEXP (*coerce)(SEXP, SEXPTYPE);
    SEXP (*copy_object)(SEXP);
    SEXP (*copy_shallow)(SEXP);
    void (*copy_attributes)(SEXP, SEXP);
    void (*copy_no_ts)(SEXP, SEXP);
    SEXP (*get_attribute)(SEXP, SEXP);
    SEXP (*get_option)(SEXP);
    SEXP (*set_attribute)(SEXP, SEXP, SEXP);
    void (*set_attributes)(SEXP, SEXP);
    void (*set_object_bit)(SEXP, int);
    int (*rows)(SEXP);
    int (*cols)(SEXP);
    R_len_t (*object_length)(SEXP);
    int (*vector_length)(SEXP);
    R_xlen_t (*size)(SEXP);
    const void *(*read_data)(SEXP);
    const void *(*maybe_data)(SEXP);
    void *(*write_data)(SEXP);
    int (*get_logical)(SEXP, R_xlen_t);
    int (*get_integer)(SEXP, R_xlen_t);
    double (*get_real)(SEXP, R_xlen_t);
    Rcomplex (*get_complex)(SEXP, R_xlen_t);
    Rbyte (*get_raw)(SEXP, R_xlen_t);
    void (*put_logical)(SEXP, R_xlen_t, int);
    void (*put_integer)(SEXP, R_xlen_t, int);
    void (*put_real)(SEXP, R_xlen_t, double);
    void (*put_complex)(SEXP, R_xlen_t, Rcomplex);
    void (*put_raw)(SEXP, R_xlen_t, Rbyte);
    SEXP (*element)(SEXP, R_xlen_t);
    SEXP (*read_string)(SEXP, R_xlen_t);
    void (*write_string)(SEXP, R_xlen_t, SEXP);
    SEXP (*set_element)(SEXP, R_xlen_t, SEXP);
    SEXP (*pair)(SEXP, SEXP);
    SEXP (*pair_to_vector)(SEXP);
    SEXP (*duplicates)(SEXP, Rboolean);
    SEXP (*set_car)(SEXP, SEXP);
    SEXP (*set_cdr)(SEXP, SEXP);
    void (*set_tag)(SEXP, SEXP);
    void (*raise_error)(SEXP, const char *, va_list) __attribute__((noreturn));
    void (*raise_warning)(SEXP, const char *, va_list);
    void (*fail)(const char *, ...) __attribute__((noreturn));
    void (*interrupt)(void);
    void (*check_stack)(size_t);
} RLiveAPI;
extern attribute_hidden const RLiveAPI R_live_api;
attribute_hidden void R_live_fail(const char *, ...) __attribute__((noreturn));
extern attribute_hidden _Thread_local RLiveInterpreter *R_live
    __attribute__((tls_model("initial-exec")));

/* Select the calling interpreter's storage, including for compiled
   extensions entering through the standard libR symbols. Taking the
   address keeps these lvalues and preserves the session's data ABI. */
#define R_EXEC_STATE(name, field) (*(R_live ? &R_live->field : &name))

/* A worker can reach only its own private objects and session objects.
   Publication clears this byte before any other worker can see the value.
   Load just this byte. Otherwise GCC can combine a test of TYPEOF and
   ownership into a single word load spanning the session's refcount. */
#define R_LIVE_PRIVATE(x) __atomic_load_n(&(x)->sxpinfo.worker, __ATOMIC_RELAXED)
#define R_LIVE_FOREIGN(x) (!R_LIVE_PRIVATE(x))

#ifdef R_LIVE_HEAP
attribute_hidden void R_live_error(SEXP, const char *, va_list) __attribute__((noreturn));
attribute_hidden void R_live_warning(SEXP, const char *, va_list);
#endif

#endif
