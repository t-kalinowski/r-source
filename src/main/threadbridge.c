/*
 * Experimental shared-payload bridge for isolated R interpreters.
 * Copyright (C) 2026
 * Distributed under the same GPL terms as R.
 *
 * The descriptor graph contains no receiver-accessible SEXP. Its only
 * borrowed memory is atomic-vector element storage. Graphs and main-thread
 * ALTREP views own references. Worker views borrow for one task.
 */
#ifdef HAVE_CONFIG_H
# include <config.h>
#endif
#define R_USE_SIGNALS 1
#include <Defn.h>
#include <Internal.h>
#include <Rthreadbridge.h>
#include <R_ext/Altrep.h>
#include <stdint.h>
#include <limits.h>

#define RT_USER_DATABASE(rho) \
    (OBJECT(rho) && inherits((rho), "UserDefinedDatabase"))

enum {
    RT_BASE_ENV = 100, RT_BASE_NS, RT_EMPTY_ENV, RT_NAMESPACE,
    RT_MISSING, RT_UNBOUND, RT_NA_STRING, RT_NATIVE_CALL, RT_FUTURE
};

/* These distribution namespaces are already loaded at worker startup.
   An index identifies the receiver's private namespace and method table.
   No caller-side environment or promise is published to a worker. */
static const char *const rt_namespaces[] = { "stats", "utils" };
#define RT_NAMESPACES (int)(sizeof(rt_namespaces) / sizeof(rt_namespaces[0]))

typedef struct {
    size_t name, value;
    int locked, missing;
} RTBinding;

typedef struct RTImport {
    size_t package, name, value;
    struct RTImport *next;
} RTImport;

typedef struct RTBuffer RTBuffer;
#define RT_CACHE_PAGE 256
typedef struct {
    const char *data;
    int length;
    cetype_t encoding;
} RTString;
typedef struct {
    size_t *index, count;
    RTString *values;
} RTStrings;

struct RTBuffer {
    RTRelease release;
    unsigned int references;
    unsigned long generation;
    R_xlen_t length;
    const void *data;
    RTStrings *strings;
    int scalar_type; /* element type of a packed list */
    size_t bytes;
    /* Only the owner uses the root and links in the pin table. */
    SEXP root;
    RTBuffer **previous, *next;
    /* A joined list owns one immutable buffer per map batch. All
       batches except the last have the same length. */
    R_xlen_t stride;
    RTBuffer *parts[];
};

typedef struct {
    int type;
    unsigned char object, complete_env, lock_env;
    unsigned char encoding;
    size_t attr, a;
    /* The node type determines the remaining edges and owned storage.
       Even a scalar job includes the caller's enclosing frames. */
    union {
        struct { size_t b, c; };
        struct { size_t length, bytes; };
        struct { size_t nbindings, binding_capacity; };
    };
    union {
        void *payload; /* small constants and decoded instructions */
        char *text;
        size_t *elements;
        RTBinding *bindings;
    };
    RTBuffer *buffer;
} RTNode;

struct RTGraph {
    RTRelease release;
    unsigned long generation;
    RTImport *imports;
    RTDependency *dependencies;
    SEXP held_results; /* only the submitting session touches this list */
    RTNode *nodes;
    size_t count, capacity, root, environment, values, global;
    size_t descriptor_bytes, shared_bytes;
    int task, references;
};

typedef struct { SEXP key; size_t id; } RTMapEntry;
typedef struct {
    RTGraph *graph;
    RTMapEntry *map;
    size_t map_size, map_count;
    SEXP value, environment, namespaces[RT_NAMESPACES], values;
    SEXP temporaries;
    PROTECT_INDEX temporary_index;
    int succeeded, depth, bytecode_constants, shared;
} RTCapture;

typedef struct RTShadow {
    SEXP symbol;
    struct RTShadow *next;
} RTShadow;

typedef struct RTBound {
    SEXP formals, single;
    const struct RTBound *parent;
    RTShadow *assigned;
    int dynamic_assignment;
} RTBound;

typedef struct { RTGraph *graph; SEXP cache; int depth; } RTRestore;

static R_altrep_class_t rt_integer, rt_real, rt_logical, rt_raw, rt_complex, rt_character, rt_list;
static RTEnqueue rt_enqueue;
static void *rt_origin;
static SEXP rt_task;
static RTGraph *rt_input;
static size_t rt_worker_copy_bytes;
static RTBuffer **rt_pinned;
static size_t rt_pinned_count, rt_bucket_count;
static size_t rt_pinned_bytes, rt_detached_bytes, rt_snapshot_bytes;
/* Zero denotes private storage. One detachment redirects all current main
   buffers, including views forwarded through completed result graphs. */
static unsigned long rt_generation = 1;

static size_t rt_capture_node(RTCapture *, SEXP);
static size_t rt_capture_env(RTCapture *, SEXP, int);
static size_t rt_capture_attributes(RTCapture *, SEXP);
static void rt_scan(RTCapture *, SEXP, SEXP, const RTBound *);
static SEXP rt_restore_node(RTRestore *, size_t);
static RTBuffer *rt_buffer(SEXP);
static void rt_drop(RTBuffer *);
static SEXP rt_local(SEXP);

static size_t rt_element_size(int type)
{
    switch (type) {
    case INTSXP: case LGLSXP: return sizeof(int);
    case REALSXP: return sizeof(double);
    case CPLXSXP: return sizeof(Rcomplex);
    case RAWSXP: return sizeof(Rbyte);
    default: error("unsupported thread vector type");
    }
    return 0;
}

static int rt_atomic_type(int type)
{
    return type == INTSXP || type == LGLSXP || type == REALSXP ||
           type == CPLXSXP || type == RAWSXP;
}

static void *rt_allocate(RTGraph *g, size_t n, size_t size)
{
    if (n && size > SIZE_MAX / n)
        error("thread snapshot is too large");
    size_t bytes = n * size;
    void *p = calloc(bytes ? bytes : 1, 1);
    if (!p) error("cannot allocate thread snapshot");
    if (g) g->descriptor_bytes += bytes;
    return p;
}

static char *rt_string(RTGraph *g, const char *p, size_t n)
{
    if (n == SIZE_MAX) error("thread string is too large");
    char *s = rt_allocate(g, n + 1, 1);
    memcpy(s, p, n);
    return s;
}

static size_t rt_hash(SEXP x)
{
    uintptr_t k = (uintptr_t) x;
    k >>= 3;
    k ^= k >> 17;
    k *= (uintptr_t) 0x9e3779b1U;
    return (size_t) k;
}

static void rt_map_grow(RTCapture *c)
{
    size_t n = c->map_size ? c->map_size * 2 : 32;
    if (n < c->map_size || n > SIZE_MAX / sizeof(RTMapEntry))
        error("thread identity map is too large");
    RTMapEntry *map = calloc(n, sizeof(*map));
    if (!map) error("cannot allocate thread identity map");
    for (size_t i = 0; i < c->map_size; i++) {
        if (!c->map[i].key) continue;
        size_t at = rt_hash(c->map[i].key) & (n - 1);
        while (map[at].key) at = (at + 1) & (n - 1);
        map[at] = c->map[i];
    }
    free(c->map);
    c->map = map;
    c->map_size = n;
}

static int rt_map_find(RTCapture *c, SEXP x, size_t *id)
{
    if (!c->map_size) return 0;
    size_t at = rt_hash(x) & (c->map_size - 1);
    while (c->map[at].key) {
        if (c->map[at].key == x) { *id = c->map[at].id; return 1; }
        at = (at + 1) & (c->map_size - 1);
    }
    return 0;
}

static void rt_map_insert(RTCapture *c, SEXP x, size_t id)
{
    if (!c->map_size || (c->map_count + 1) * 2 >= c->map_size)
        rt_map_grow(c);
    size_t at = rt_hash(x) & (c->map_size - 1);
    while (c->map[at].key) at = (at + 1) & (c->map_size - 1);
    c->map[at].key = x;
    c->map[at].id = id;
    c->map_count++;
}

static size_t rt_new_node(RTCapture *c, int type)
{
    RTGraph *g = c->graph;
    if (g->count >= 1000000)
        error("thread snapshot exceeds one million metadata nodes");
    if (g->count == g->capacity) {
        size_t old = g->capacity, n = old ? old * 2 : 8;
        RTNode *p = realloc(g->nodes, n * sizeof(*p));
        if (!p) error("cannot grow thread snapshot");
        memset(p + old, 0, (n - old) * sizeof(*p));
        g->nodes = p;
        g->capacity = n;
        g->descriptor_bytes += (n - old) * sizeof(*p);
    }
    size_t id = g->count++;
    g->nodes[id].type = type;
    return id;
}

/* The identity table is also the collector's root set. Only the origin
   inserts and removes entries, even when the last view dies elsewhere.
   A queued release remains a root until the owner processes it. */
attribute_hidden void R_thread_visit_roots(void (*visit)(SEXP, SEXP *), SEXP *list)
{
    for (size_t i = 0; i < rt_bucket_count; i++)
        for (RTBuffer *p = rt_pinned[i]; p; p = p->next)
            visit(p->root, list);
}

static void rt_unpin(RTBuffer *buffer)
{
    *buffer->previous = buffer->next;
    if (buffer->next) buffer->next->previous = buffer->previous;
    rt_pinned_bytes -= buffer->bytes;
    buffer->root = NULL;
    if (!--rt_pinned_count) {
        free(rt_pinned);
        rt_pinned = NULL;
        rt_bucket_count = 0;
    }
}

static R_xlen_t rt_part_count(const RTBuffer *buffer)
{ return buffer->stride ? 1 + (buffer->length - 1) / buffer->stride : 0; }

static void rt_destroy_buffer(RTRelease *item)
{
    RTBuffer *buffer = (RTBuffer *) item;
    for (R_xlen_t i = 0; i < rt_part_count(buffer); i++)
        rt_drop(buffer->parts[i]);
    if (buffer->root) rt_unpin(buffer);
    else if (buffer->data) {
        rt_snapshot_bytes -= buffer->bytes;
        free((void *) buffer->data);
    }
    if (buffer->strings) {
        free(buffer->strings->index);
        free(buffer->strings->values);
        free(buffer->strings);
    }
    free(buffer);
}

static void rt_retain(RTBuffer *buffer)
{
    __atomic_add_fetch(&buffer->references, 1U, __ATOMIC_RELAXED);
}

static void rt_drop(RTBuffer *buffer)
{
    if (__atomic_sub_fetch(&buffer->references, 1U, __ATOMIC_ACQ_REL)) return;
    /* Removing an owned root cannot allocate or enter R. Only a last
       drop from another interpreter needs to wake the origin. */
    if (buffer->release.origin == rt_origin) rt_destroy_buffer(&buffer->release);
    else rt_enqueue(&buffer->release);
}

static RTBuffer *rt_alloc_buffer(RTGraph *g, R_xlen_t length, size_t parts)
{
    RTBuffer *buffer = rt_allocate(g, 1, sizeof(*buffer) + parts * sizeof(RTBuffer *));
    buffer->release.origin = rt_origin;
    buffer->release.destroy = rt_destroy_buffer;
    buffer->references = 1;
    buffer->length = length;
    return buffer;
}

static RTBuffer *rt_new_buffer(RTGraph *g, RTNode *node)
{
    RTBuffer *buffer = rt_alloc_buffer(g, (R_xlen_t)node->length, 0);
    buffer->bytes = node->bytes;
    node->buffer = buffer;
    return buffer;
}

static RTBuffer *rt_existing(SEXP x)
{
    if (!rt_pinned_count) return NULL;
    RTBuffer **bucket = &rt_pinned[rt_hash(x) & (rt_bucket_count - 1)];
    for (RTBuffer *p = *bucket; p; p = p->next) {
        if (p->root != x) continue;
        /* A final drop on another interpreter may already have queued this
           buffer for destruction. A zero count cannot be resurrected. */
        unsigned int refs = __atomic_load_n(&p->references, __ATOMIC_RELAXED);
        while (refs) {
            if (__atomic_compare_exchange_n(&p->references, &refs, refs + 1,
                    0, __ATOMIC_RELAXED, __ATOMIC_RELAXED)) {
                return p;
            }
        }
    }
    return NULL;
}

static void rt_link_root(RTBuffer **table, size_t size, RTBuffer *buffer)
{
    RTBuffer **bucket = &table[rt_hash(buffer->root) & (size - 1)];
    buffer->previous = bucket;
    buffer->next = *bucket;
    if (*bucket) (*bucket)->previous = &buffer->next;
    *bucket = buffer;
}

static void rt_pin(RTBuffer *buffer, SEXP x)
{
    if (rt_pinned_count == rt_bucket_count) {
        size_t size = rt_bucket_count ? rt_bucket_count * 2 : 32;
        RTBuffer **table = calloc(size, sizeof(*table));
        if (!table) error("cannot grow thread root table");
        for (size_t i = 0; i < rt_bucket_count; i++) {
            RTBuffer *next;
            for (RTBuffer *p = rt_pinned[i]; p; p = next) {
                next = p->next;
                rt_link_root(table, size, p);
            }
        }
        free(rt_pinned);
        rt_pinned = table;
        rt_bucket_count = size;
    }
    MARK_NOT_MUTABLE(x);
    buffer->root = x;
    if (!rt_origin) buffer->generation = rt_generation;
    rt_link_root(rt_pinned, rt_bucket_count, buffer);
    rt_pinned_count++;
    rt_pinned_bytes += buffer->bytes;
}

static void rt_borrow(RTGraph *g, RTNode *node, SEXP x)
{
    node->buffer = rt_existing(x);
    if (node->buffer) return;
    RTBuffer *buffer = rt_new_buffer(g, node);
    const void *data = DATAPTR_RO(x);
    rt_pin(buffer, x);
    buffer->data = data;
}

/* Copy each distinct string once, leaving the immutable index intact. */
static void rt_copy_strings(RTBuffer *buffer, char *data)
{
    RTStrings *strings = buffer->strings;
    for (size_t i = 0; i < strings->count; i++) {
        RTString *s = strings->values + i;
        if (!s->data) continue; /* NA */
        size_t bytes = (size_t)s->length + 1;
        memcpy(data, s->data, bytes);
        s->data = data;
        data += bytes;
    }
}

attribute_hidden void R_thread_graph_retain(RTGraph *g)
{ ++g->references; }

attribute_hidden void R_thread_graph_drop(RTGraph *g)
{
    if (--g->references) return;
    /* Submitted graphs already belong to the main interpreter. Only
       result graphs need a trip back to the producing worker. */
    if (g->release.origin == rt_origin) g->release.destroy(&g->release);
    else rt_enqueue(&g->release);
}

attribute_hidden size_t R_thread_graph_bytes(const RTGraph *g)
{ return g ? g->descriptor_bytes : 0; }

attribute_hidden size_t R_thread_graph_shared_bytes(const RTGraph *g)
{ return g ? g->shared_bytes : 0; }

attribute_hidden RTDependency *R_thread_dependencies(RTGraph *g)
{ return g ? g->dependencies : NULL; }

attribute_hidden size_t R_thread_pinned_bytes(void) { return rt_pinned_bytes; }
attribute_hidden size_t R_thread_detached_bytes(void) { return rt_detached_bytes; }
attribute_hidden size_t R_thread_snapshot_bytes(void) { return rt_snapshot_bytes; }

static void rt_destroy_graph(RTRelease *item)
{
    RTGraph *g = (RTGraph *) item;
    if (g->held_results) R_ReleaseObject(g->held_results);
    while (g->imports) {
        RTImport *entry = g->imports;
        g->imports = entry->next;
        free(entry);
    }
    for (size_t i = 0; i < g->count; i++) {
        RTNode *n = g->nodes + i;
        free(n->payload);
        if (n->buffer) rt_drop(n->buffer);
    }
    free(g->nodes);
    free(g);
}

attribute_hidden int R_thread_graph_borrows_main(const RTGraph *g)
{
    return g && g->generation == rt_generation;
}

attribute_hidden int R_thread_detach_inputs(void)
{
    /* No worker is reading these buffers. Redirect every alias at once and
       immediately let the collector reclaim the original vector. */
    for (size_t i = 0; i < rt_bucket_count; ) {
        RTBuffer *buffer = rt_pinned[i];
        if (!buffer) { i++; continue; }
        void *copy = malloc(buffer->bytes);
        if (!copy) return 0;
        if (buffer->strings) rt_copy_strings(buffer, copy);
        else memcpy(copy, buffer->data, buffer->bytes);
        buffer->data = copy;
        rt_detached_bytes += buffer->bytes;
        rt_snapshot_bytes += buffer->bytes;
        rt_unpin(buffer);
    }
    rt_generation++;
    return 1;
}

static int rt_bound(SEXP sym, const RTBound *bound)
{
    for (; bound; bound = bound->parent) {
        if (bound->single == sym) return 1;
        for (SEXP p = bound->formals; p != R_NilValue; p = CDR(p))
            if (TAG(p) == sym) return 1;
    }
    return 0;
}

static int rt_symbol_named(SEXP x, const char *s)
{
    return TYPEOF(x) == SYMSXP && !strcmp(CHAR(PRINTNAME(x)), s);
}

static void rt_note_assignment(RTBound *scope, SEXP symbol)
{
    for (RTShadow *p = scope->assigned; p; p = p->next)
        if (p->symbol == symbol) return;
    RTShadow *p = (RTShadow *)R_alloc(1, sizeof(*p));
    p->symbol = symbol;
    p->next = scope->assigned;
    scope->assigned = p;
}

/* A local binding may replace a special form before its use.  This pass is
   deliberately conservative, including assignments after an earlier use.
   Assignments inside a nested function belong to that function's scope. */
static void rt_collect_assignments(SEXP expr, RTBound *scope, int depth)
{
    if (depth > 512) error("thread capture expression is too deeply nested");
    if (TYPEOF(expr) == BCODESXP) expr = R_BytecodeExpr(expr);
    if (TYPEOF(expr) == EXPRSXP) {
        for (R_xlen_t i = 0; i < XLENGTH(expr); i++)
            rt_collect_assignments(VECTOR_ELT(expr, i), scope, depth + 1);
        return;
    }
    if (TYPEOF(expr) != LANGSXP) return;
    SEXP op = CAR(expr), args = CDR(expr);
    if (rt_symbol_named(op, "function")) return;
    /* Removing a binding can expose an outer value of the same name. */
    if (rt_symbol_named(op, "rm") || rt_symbol_named(op, "remove"))
        scope->dynamic_assignment = 1;
    if ((rt_symbol_named(op, "<-") || rt_symbol_named(op, "=") ||
         rt_symbol_named(op, "<<-")) && args != R_NilValue &&
        TYPEOF(CAR(args)) == SYMSXP)
        rt_note_assignment(scope, CAR(args));
    if (rt_symbol_named(op, "assign")) {
        if (args != R_NilValue && TYPEOF(CAR(args)) == STRSXP &&
            XLENGTH(CAR(args)) == 1 && STRING_ELT(CAR(args), 0) != NA_STRING)
            rt_note_assignment(scope, installChar(STRING_ELT(CAR(args), 0)));
        else scope->dynamic_assignment = 1;
    }
    for (SEXP p = args; p != R_NilValue; p = CDR(p))
        rt_collect_assignments(CAR(p), scope, depth + 1);
}

static int rt_operator_shadowed(SEXP symbol, const RTBound *scope)
{
    if (rt_bound(symbol, scope)) return 1;
    for (; scope; scope = scope->parent) {
        if (scope->dynamic_assignment) return 1;
        for (RTShadow *p = scope->assigned; p; p = p->next)
            if (p->symbol == symbol) return 1;
    }
    return 0;
}

/* Match primitive aliases and unmasked base functions. Do not force a
   promise or invoke an active binding to discover what it calls. */
static const char *rt_resolved_operator(SEXP op, SEXP env,
                                        const RTBound *scope)
{
    if (TYPEOF(op) == BUILTINSXP || TYPEOF(op) == SPECIALSXP)
        return PRIMNAME(op);
    if (TYPEOF(op) != SYMSXP || rt_operator_shadowed(op, scope)) return NULL;
    for (SEXP rho = env; rho != R_EmptyEnv && rho != R_NilValue;
         rho = ENCLOS(rho)) {
        if (RT_USER_DATABASE(rho)) return NULL;
        R_BindingType_t kind = R_GetBindingType(op, rho);
        if (kind == R_BindingTypeUnbound) continue;
        if (kind == R_BindingTypeActive) return NULL;
        if (rho == R_BaseEnv || rho == R_BaseNamespace) return CHAR(PRINTNAME(op));
        SEXP value = R_GetVarLocValue(R_findVarLocInFrame(rho, op));
        if (TYPEOF(value) == PROMSXP) {
            if (PRVALUE(value) == R_UnboundValue) return NULL;
            value = PRVALUE(value);
        }
        if (TYPEOF(value) == BUILTINSXP || TYPEOF(value) == SPECIALSXP)
            return PRIMNAME(value);
        if (TYPEOF(value) == CLOSXP || value == R_MissingArg) return NULL;
    }
    return NULL;
}

static int rt_namespace_index(RTCapture *c, SEXP env)
{
    for (int i = 0; i < RT_NAMESPACES; ++i)
        if (env == c->namespaces[i]) return i;
    return -1;
}

static int rt_namespace_promise(RTCapture *c, SEXP symbol, SEXP promise)
{
    for (int i = 0; i < RT_NAMESPACES; ++i) {
        SEXP ns = c->namespaces[i];
        if (ns == R_UnboundValue) continue;
        if (R_GetBindingType(symbol, ns) == R_BindingTypeDelayed &&
            findVarInFrame(ns, symbol) == promise) return i;
    }
    return -1;
}

static void rt_capture_binding(RTCapture *c, SEXP env, SEXP symbol,
                               int function_position)
{
    if (R_BindingIsActive(symbol, env))
        error("thread capture does not support active binding '%s'",
              CHAR(PRINTNAME(symbol)));
    size_t eid = rt_capture_env(c, env, 0);
    size_t sid = rt_capture_node(c, symbol);
    RTGraph *g = c->graph;
    for (size_t i = 0; i < g->nodes[eid].nbindings; i++)
        if (g->nodes[eid].bindings[i].name == sid) return;
    RTNode *n = g->nodes + eid;
    if (n->nbindings == n->binding_capacity) {
        size_t old = n->binding_capacity, size = old ? old * 2 : 8;
        RTBinding *p = realloc(n->bindings, size * sizeof(*p));
        if (!p) error("cannot grow captured environment");
        memset(p + old, 0, (size - old) * sizeof(*p));
        n->bindings = p;
        n->binding_capacity = size;
        g->descriptor_bytes += (size - old) * sizeof(*p);
    }
    size_t at = n->nbindings++;
    n->bindings[at].name = sid;
    n->bindings[at].locked = R_BindingIsLocked(symbol, env);
    R_varloc_t location = R_findVarLocInFrame(env, symbol);
    n->bindings[at].missing = R_GetVarLocMISSING(location);
    SEXP value = PROTECT(R_GetVarLocValue(location));
    if (function_position && g->task)
        R_thread_prepare_function(TYPEOF(value) == PROMSXP ? PRVALUE(value) : value);
    size_t vid;
    int package = TYPEOF(value) == PROMSXP && PRVALUE(value) == R_UnboundValue ?
        rt_namespace_promise(c, symbol, value) : -1;
    if (package >= 0) {
        /* Attached package bindings can alias the namespace's original
           promise. Resolve that exact binding privately, never by spelling. */
        vid = rt_new_node(c, RT_NAMESPACE);
        g->nodes[vid].a = package;
        g->nodes[vid].b = sid;
    } else vid = rt_capture_node(c, value);
    g->nodes[eid].bindings[at].value = vid;
    UNPROTECT(1);
}

static void rt_lookup(RTCapture *c, SEXP sym, SEXP env, int function_position)
{
    if (sym == R_MissingArg || sym == R_UnboundValue) return;
    if (sym == R_SeedsSymbol)
        error("thread capture does not import .Random.seed; use set.seed() in the job");
    if (rt_symbol_named(sym, ".GlobalEnv"))
        error("thread capture cannot access .GlobalEnv dynamically; reference lexical variables directly");
    for (SEXP rho = env; rho != R_EmptyEnv && rho != R_NilValue;
         rho = ENCLOS(rho)) {
        if (rho == R_BaseEnv || rho == R_BaseNamespace || rt_namespace_index(c, rho) >= 0)
            return;
        if (RT_USER_DATABASE(rho))
            error("thread capture does not support database environments");
        R_BindingType_t kind = R_GetBindingType(sym, rho);
        if (kind == R_BindingTypeUnbound) continue;
        if (kind == R_BindingTypeActive)
            error("thread capture does not support active binding '%s'",
                  CHAR(PRINTNAME(sym)));
        rt_capture_binding(c, rho, sym, function_position);
        if (!function_position) return;
        SEXP value = R_GetVarLocValue(R_findVarLocInFrame(rho, sym));
        if (TYPEOF(value) == PROMSXP) {
            if (PRVALUE(value) == R_UnboundValue) continue;
            value = PRVALUE(value);
        }
        if (TYPEOF(value) == CLOSXP || TYPEOF(value) == BUILTINSXP ||
            TYPEOF(value) == SPECIALSXP || value == R_MissingArg) return;
        /* Preserve this data binding and continue: findFun() would skip it. */
    }
    /* A name that is local at evaluation time need not exist at capture time. */
}

/* A fresh identity, rooted by execute_task, also holds the job's imports.
   An old wrapper keeps its tag alive and cannot match a later task. */
attribute_hidden SEXP R_thread_begin_task(void)
{
    rt_task = R_NewEnv(R_EmptyEnv, FALSE, 0);
    return rt_task;
}

attribute_hidden size_t R_thread_end_task(void)
{
    size_t bytes = rt_worker_copy_bytes;
    rt_worker_copy_bytes = 0;
    rt_task = NULL;
    rt_input = NULL;
    return bytes;
}

attribute_hidden SEXP R_thread_export(SEXP pkg, SEXP name)
{
    if (!rt_task) return R_UnboundValue;
    SEXP table = findVarInFrame(rt_task, pkg);
    return table == R_UnboundValue ? R_UnboundValue : findVarInFrame(table, name);
}

/* Base higher-order functions such as lapply dispatch from their own
   namespace. At the global step of that search, use the job's snapshot. */
attribute_hidden SEXP R_thread_method_scope(void)
{
    return rt_task && ENCLOS(rt_task) != R_EmptyEnv ? ENCLOS(rt_task) : R_GlobalEnv;
}

static SEXP rt_literal_name(SEXP x)
{
    if (x != R_UnboundValue && TYPEOF(x) == SYMSXP) return x;
    if (TYPEOF(x) == STRSXP && XLENGTH(x) == 1 && STRING_ELT(x, 0) != NA_STRING)
        return installTrChar(STRING_ELT(x, 0));
    return R_NilValue;
}

/* Capture must not run an active binding, force a promise or cause package
   startup as a side effect of inspecting an unevaluated expression. */
static SEXP rt_resolved_binding(SEXP env, SEXP name)
{
    R_BindingType_t type = R_GetBindingType(name, env);
    if (type == R_BindingTypeUnbound) return R_UnboundValue;
    if (type == R_BindingTypeActive)
        error("thread capture does not support active binding '%s'", CHAR(PRINTNAME(name)));
    SEXP value = R_GetVarLocValue(R_findVarLocInFrame(env, name));
    if (TYPEOF(value) == PROMSXP) {
        value = PRVALUE(value);
        if (value == R_UnboundValue)
            error("resolve namespace binding '%s' in the caller before submission",
                  CHAR(PRINTNAME(name)));
    }
    return value;
}

static void rt_capture_import(RTCapture *c, SEXP args)
{
    if (length(args) != 2) return;
    SEXP pkg = rt_literal_name(CAR(args)), name = rt_literal_name(CADR(args));
    if (pkg == R_NilValue || name == R_NilValue || pkg == R_BaseSymbol) return;
    SEXP ns = findVarInFrame(R_NamespaceRegistry, pkg);
    if (ns != R_UnboundValue && rt_namespace_index(c, ns) >= 0) return;
    SEXP value = R_UnboundValue;
    if (R_thread_worker) {
        /* A closure returned to a continuation can use the same imports. */
        value = R_thread_export(pkg, name);
    } else if (ns != R_UnboundValue) {
        SEXP info = rt_resolved_binding(ns, install(".__NAMESPACE__."));
        SEXP exports = rt_resolved_binding(info, install("exports"));
        SEXP sym = rt_literal_name(rt_resolved_binding(exports, name));
        if (sym == R_NilValue)
            error("'%s' is not exported by '%s'", CHAR(PRINTNAME(name)), CHAR(PRINTNAME(pkg)));
        for (SEXP env = ns; env != R_EmptyEnv && env != R_GlobalEnv; env = ENCLOS(env)) {
            value = rt_resolved_binding(env, sym);
            if (value != R_UnboundValue) break;
        }
    }
    if (value == R_UnboundValue) return;
    RTGraph *g = c->graph;
    size_t pid = rt_capture_node(c, pkg), sid = rt_capture_node(c, name);
    for (RTImport *p = g->imports; p; p = p->next)
        if (p->package == pid && p->name == sid) return;
    RTImport *entry = rt_allocate(g, 1, sizeof(*entry));
    entry->package = pid;
    entry->name = sid;
    entry->next = g->imports;
    g->imports = entry;
    PROTECT(value);
    entry->value = rt_capture_node(c, value);
    UNPROTECT(1);
}

static void rt_lookup_string(RTCapture *c, SEXP x, SEXP env,
                             const RTBound *bound, int function)
{
    if (TYPEOF(x) != STRSXP) return;
    SEXP sym = rt_literal_name(x);
    /* A function lookup can skip a locally bound non-function. */
    if (sym != R_NilValue && (function || !rt_bound(sym, bound)))
        rt_lookup(c, sym, env, function);
}

/* Treat a literal name in an inherited lookup like a lexical reference.
   An explicit target frame already has its own capture rules. Do not
   evaluate arguments to discover the frame, names, mode or inheritance. */
static void rt_lookup_names(RTCapture *c, const char *fun, SEXP args, SEXP env,
                            const RTBound *bound)
{
    if (args == R_NilValue) return;
    int call = !strcmp(fun, "do.call"), many = !strcmp(fun, "mget");
    if (TAG(args) != R_NilValue && !rt_symbol_named(TAG(args), call ? "what" : "x"))
        return;
    int search = !many, function = call;
    int position = 1;
    for (SEXP p = CDR(args); p != R_NilValue; p = CDR(p)) {
        SEXP name = TAG(p), value = CAR(p);
        if (call) {
            if (name == R_NilValue && ++position >= 4) return;
            if (rt_symbol_named(name, "envir")) return;
        } else if (rt_symbol_named(name, "inherits")) {
            search = IS_SCALAR(value, LGLSXP) && LOGICAL_ELT(value, 0) == TRUE;
        } else if (rt_symbol_named(name, "mode")) {
            function = TYPEOF(value) == STRSXP && XLENGTH(value) == 1 &&
                !strcmp(CHAR(STRING_ELT(value, 0)), "function");
        } else if (!rt_symbol_named(name, "ifnotfound")) return;
    }
    if (!search) return;
    SEXP x = CAR(args);
    if (!many || TYPEOF(x) != LANGSXP)
        rt_lookup_string(c, x, env, bound, function);
    else {
        const char *op = rt_resolved_operator(CAR(x), env, bound);
        if (op && !strcmp(op, "c"))
            for (SEXP p = CDR(x); p != R_NilValue; p = CDR(p))
                rt_lookup_string(c, CAR(p), env, bound, function);
    }
}

/* A literal UseMethod call names its family of methods, including
   .default and later choices reached by NextMethod. Search ordinary
   lexical frames only, without resolving a package or forcing a promise. */
static void rt_capture_methods(RTCapture *c, SEXP generic, SEXP env)
{
    if (TYPEOF(generic) != STRSXP || XLENGTH(generic) != 1 ||
        STRING_ELT(generic, 0) == NA_STRING) return;
    const char *prefix = translateChar(STRING_ELT(generic, 0));
    size_t len = strlen(prefix);
    for (SEXP rho = env; rho != R_EmptyEnv && rho != R_NilValue;
         rho = ENCLOS(rho)) {
        /* R_IsNamespaceEnv reads .__NAMESPACE__. and can run an active
           binding. Only a direct metadata binding marks a namespace. */
        if (rho == R_BaseEnv || rho == R_BaseNamespace || RT_USER_DATABASE(rho) ||
            R_IsPackageEnv(rho) ||
            R_GetBindingType(R_NamespaceEnvSymbol, rho) == R_BindingTypeValue) break;
        SEXP names = PROTECT(R_lsInternal3(rho, TRUE, FALSE));
        for (R_xlen_t i = 0; i < XLENGTH(names); i++) {
            SEXP name = STRING_ELT(names, i);
            const char *s = translateChar(name);
            if (strncmp(s, prefix, len) || s[len] != '.') continue;
            SEXP sym = installTrChar(name);
            if (R_BindingIsActive(sym, rho))
                error("thread capture does not support active binding '%s'", s);
            SEXP value = R_GetVarLocValue(R_findVarLocInFrame(rho, sym));
            if (TYPEOF(value) == PROMSXP) value = PRVALUE(value);
            if (isFunction(value) || value == R_UnboundValue)
                rt_capture_binding(c, rho, sym, 1);
        }
        UNPROTECT(1);
        if (rho == R_GlobalEnv) break;
    }
}

static void rt_scan(RTCapture *c, SEXP expr, SEXP env, const RTBound *bound)
{
    if (++c->depth > 512) error("thread capture expression is too deeply nested");
    if (TYPEOF(expr) == BCODESXP) expr = R_BytecodeExpr(expr);
    if (TYPEOF(expr) == SYMSXP) {
        /* The evaluator resolves ..n through the nearest ... binding.
           Capture the promises, leaving indexing and forcing to R. */
        SEXP name = DDVAL(expr) ? R_DotsSymbol : expr;
        if (!rt_bound(name, bound)) rt_lookup(c, name, env, 0);
    } else if (TYPEOF(expr) == LANGSXP) {
        SEXP op = CAR(expr), args = CDR(expr);
        if (TYPEOF(op) == SYMSXP) rt_lookup(c, op, env, 1);
        else rt_scan(c, op, env, bound);
        const char *target = rt_resolved_operator(op, env, bound);
#define RT_CALL(name) (target && !strcmp(target, (name)))
        if (RT_CALL("quote") || RT_CALL("expression")) {
            /* Quoted symbols are data. */
        } else if (RT_CALL("{")) {
            /* Only a direct assignment in an ordinary block definitely
               binds a local name for the statements that follow. Scan its
               right-hand side in the previous scope. A function-position
               lookup still has to search past non-function bindings. */
            for (SEXP p = args; p != R_NilValue; p = CDR(p)) {
                SEXP stmt = CAR(p);
                rt_scan(c, stmt, env, bound);
                if (TYPEOF(stmt) != LANGSXP || CDR(stmt) == R_NilValue ||
                    TYPEOF(CADR(stmt)) != SYMSXP) continue;
                const char *fn = rt_resolved_operator(CAR(stmt), env, bound);
                if (!fn || (strcmp(fn, "<-") && strcmp(fn, "="))) continue;
                RTBound *local = (RTBound *)R_alloc(1, sizeof(*local));
                *local = (RTBound){ R_NilValue, CADR(stmt), bound, NULL, 0 };
                bound = local;
            }
        } else if (RT_CALL("function") && args != R_NilValue &&
                   CDR(args) != R_NilValue) {
            SEXP formals = CAR(args);
            RTBound local = { formals, R_NilValue, bound, NULL, 0 };
            rt_collect_assignments(CADR(args), &local, 0);
            for (SEXP p = formals; p != R_NilValue; p = CDR(p))
                if (CAR(p) != R_MissingArg) rt_scan(c, CAR(p), env, &local);
            rt_scan(c, CADR(args), env, &local);
        } else if ((RT_CALL("<-") || RT_CALL("=") ||
                    RT_CALL("<<-")) && args != R_NilValue &&
                   CDR(args) != R_NilValue) {
            if (TYPEOF(CAR(args)) != SYMSXP || RT_CALL("<<-"))
                rt_scan(c, CAR(args), env, bound);
            rt_scan(c, CADR(args), env, bound);
        } else if ((RT_CALL("$") || RT_CALL("@")) &&
                   args != R_NilValue) {
            rt_scan(c, CAR(args), env, bound);
        } else if (RT_CALL("::") || RT_CALL(":::")) {
            if (RT_CALL("::")) rt_capture_import(c, args);
        } else if (RT_CALL("for") && length(args) == 3) {
            RTBound local = { R_NilValue, CAR(args), bound, NULL, 0 };
            rt_scan(c, CADR(args), env, bound);
            rt_scan(c, CADDR(args), env, &local);
        } else {
            if ((RT_CALL("...length") || RT_CALL("...names") || RT_CALL("...elt")) &&
                !rt_bound(R_DotsSymbol, bound))
                rt_lookup(c, R_DotsSymbol, env, 0);
            if (RT_CALL("UseMethod") && args != R_NilValue) {
                rt_capture_methods(c, CAR(args), env);
                if (c->environment != env)
                    rt_capture_methods(c, CAR(args), c->environment);
            }
            if (RT_CALL("get") || RT_CALL("get0") || RT_CALL("exists") ||
                RT_CALL("mget") || RT_CALL("do.call"))
                rt_lookup_names(c, target, args, env, bound);
            for (SEXP p = args; p != R_NilValue; p = CDR(p))
                if (CAR(p) != R_MissingArg) rt_scan(c, CAR(p), env, bound);
        }
#undef RT_CALL
    } else if (TYPEOF(expr) == EXPRSXP) {
        for (R_xlen_t i = 0; i < XLENGTH(expr); i++)
            rt_scan(c, VECTOR_ELT(expr, i), env, bound);
    }
    c->depth--;
}

static size_t rt_capture_env(RTCapture *c, SEXP env, int complete)
{
    if (TYPEOF(env) != ENVSXP)
        error("thread capture requires a valid promise or closure environment");
    if (OBJECT(env))
        error("thread capture does not yet support classed environments");
    size_t id;
    RTGraph *g = c->graph;
    if (!rt_map_find(c, env, &id)) {
        int package = rt_namespace_index(c, env);
        int type = env == R_BaseEnv ? RT_BASE_ENV :
                   env == R_BaseNamespace ? RT_BASE_NS :
                   package >= 0 ? RT_NAMESPACE :
                   env == R_EmptyEnv ? RT_EMPTY_ENV : ENVSXP;
        id = rt_new_node(c, type);
        rt_map_insert(c, env, id);
        if (type == RT_NAMESPACE) g->nodes[id].a = package;
        if (type != ENVSXP) return id;
        if (env == R_GlobalEnv) g->global = id;
        if (RT_USER_DATABASE(env))
            error("thread capture does not support database environments");
        g->nodes[id].lock_env = g->task || R_EnvironmentIsLocked(env);
        size_t parent = rt_capture_env(c, ENCLOS(env), 0);
        g->nodes[id].a = parent;
        size_t attributes = rt_capture_attributes(c, env);
        g->nodes[id].attr = attributes;
    }
    if (g->nodes[id].type != ENVSXP) return id;
    if (complete && !g->nodes[id].complete_env) {
        if (env == R_GlobalEnv)
            error("capturing .GlobalEnv as a value is not supported by threads");
        g->nodes[id].complete_env = 1;
        SEXP names = PROTECT(R_lsInternal3(env, TRUE, FALSE));
        for (R_xlen_t i = 0; i < XLENGTH(names); i++)
            rt_capture_binding(c, env, installChar(STRING_ELT(names, i)), 0);
        UNPROTECT(1);
    }
    return id;
}

static int rt_lazyload_call(SEXP expr)
{
    if (TYPEOF(expr) == BCODESXP) expr = R_BytecodeExpr(expr);
    if (TYPEOF(expr) != LANGSXP) return 0;
    SEXP op = CAR(expr);
    if (rt_symbol_named(op, "lazyLoadDBfetch") ||
        rt_symbol_named(op, "lazyLoadDBexec")) return 1;
    if (rt_symbol_named(op, ".Internal") && CDR(expr) != R_NilValue)
        return rt_lazyload_call(CADR(expr));
    return 0;
}

static size_t rt_capture_attributes(RTCapture *c, SEXP x)
{
    size_t first = 0, last = 0;
    for (SEXP p = ATTRIB(x); p != R_NilValue; p = CDR(p)) {
        SEXP tag = TAG(p);
        /* Source-file environments may contain connections.  Debugging source
           metadata is not part of the value snapshot. */
        if (rt_symbol_named(tag, "srcref") || rt_symbol_named(tag, "srcfile") ||
            rt_symbol_named(tag, "wholeSrcref")) continue;
        size_t id = rt_new_node(c, LISTSXP);
        if (!first) first = id;
        if (last) c->graph->nodes[last].b = id;
        last = id;
        size_t value;
        if (tag == R_DotEnvSymbol && TYPEOF(x) == LANGSXP && inherits(x, "formula")) {
            /* A formula uses this frame as a lexical parent, like a
               closure. It need not capture the whole global environment. */
            value = rt_capture_env(c, CAR(p), 0);
            rt_scan(c, x, CAR(p), NULL);
        } else value = rt_capture_node(c, CAR(p));
        size_t name = rt_capture_node(c, tag);
        c->graph->nodes[id].a = value;
        c->graph->nodes[id].c = name;
    }
    return first;
}

static int rt_own_altrep(SEXP x)
{
    return rt_enqueue &&
        (R_altrep_inherits(x, rt_integer) || R_altrep_inherits(x, rt_real) ||
         R_altrep_inherits(x, rt_logical) || R_altrep_inherits(x, rt_raw) ||
         R_altrep_inherits(x, rt_complex));
}

static void rt_copy_atomic(SEXP src, void *dst, R_xlen_t length)
{
    /* Region methods can return fewer elements than requested. */
    R_xlen_t at = 0;
    while (at < length) {
        R_xlen_t n = length - at, copied = 0;
        if (n > 1048576) n = 1048576;
        switch (TYPEOF(src)) {
        case INTSXP: copied = INTEGER_GET_REGION(src, at, n, (int *)dst + at); break;
        case LGLSXP: copied = LOGICAL_GET_REGION(src, at, n, (int *)dst + at); break;
        case REALSXP: copied = REAL_GET_REGION(src, at, n, (double *)dst + at); break;
        case CPLXSXP: copied = COMPLEX_GET_REGION(src, at, n, (Rcomplex *)dst + at); break;
        case RAWSXP: copied = RAW_GET_REGION(src, at, n, (Rbyte *)dst + at); break;
        }
        if (copied <= 0 || copied > n)
            error("invalid ALTREP region during thread capture");
        at += copied;
    }
}

/* A STRSXP contains interpreter-local pointers. Build a directory of byte
   spans and encodings once per source vector. The scratch hash only stores
   source positions, and no SEXP is ever published to another interpreter. */
static void rt_index_strings(RTGraph *g, RTBuffer *buffer, SEXP x)
{
    RTStrings *strings = buffer->strings = rt_allocate(g, 1, sizeof(*strings));
    size_t len = (size_t)buffer->length;
    strings->index = rt_allocate(g, len, sizeof(size_t));
    size_t size = 1;
    while (size < len * 2) size *= 2;
    const void *vmax = vmaxget();
    size_t *slots = (size_t *)R_alloc(size, sizeof(size_t));
    memset(slots, 0, size * sizeof(size_t));
    for (size_t i = 0; i < len; i++) {
        SEXP s = STRING_ELT(x, i);
        size_t at = rt_hash(s) & (size - 1);
        while (slots[at] && STRING_ELT(x, slots[at] - 1) != s)
            at = (at + 1) & (size - 1);
        if (!slots[at]) {
            slots[at] = i + 1;
            strings->index[i] = strings->count++;
        } else strings->index[i] = strings->index[slots[at] - 1];
    }
    vmaxset(vmax);
    strings->values = rt_allocate(g, strings->count, sizeof(RTString));
    size_t next = 0;
    for (size_t i = 0; i < len; i++) {
        if (strings->index[i] != next) continue;
        RTString *value = strings->values + next++;
        SEXP s = STRING_ELT(x, i);
        if (s == NA_STRING) continue;
        value->data = CHAR(s);
        value->length = LENGTH(s);
        value->encoding = getCharCE(s);
        size_t bytes = (size_t)value->length + 1;
        if (bytes > SIZE_MAX - buffer->bytes) error("thread string data is too large");
        buffer->bytes += bytes;
    }
}

static int rt_capture_strings(RTCapture *c, RTNode *node, SEXP x)
{
    SEXP owner = x, storage = ALTREP(x) ? R_thread_vector_data(x, &owner) : x;
    int view = ALTREP(storage) && R_altrep_inherits(storage, rt_character);
    if (ALTREP(storage) && !view) return 0;
    if (view && rt_local(storage) == R_NilValue && c->shared) {
        node->buffer = rt_buffer(storage);
        rt_retain(node->buffer);
    } else {
        if (view && rt_local(storage) != R_NilValue) {
            MARK_NOT_MUTABLE(owner);
            storage = owner = rt_local(storage);
        }
        if (c->shared) node->buffer = rt_existing(owner);
        if (!node->buffer) {
            RTBuffer *buffer = rt_new_buffer(c->graph, node);
            rt_index_strings(c->graph, buffer, storage);
            if (buffer->bytes) {
                if (c->shared) rt_pin(buffer, owner);
                else {
                    char *data = rt_allocate(c->graph, buffer->bytes, 1);
                    rt_copy_strings(buffer, data);
                    buffer->data = data;
                    rt_snapshot_bytes += buffer->bytes;
                }
            }
        }
    }
    RTBuffer *buffer = node->buffer;
    if (c->shared) c->graph->shared_bytes += buffer->bytes;
    if (buffer->generation > c->graph->generation)
        c->graph->generation = buffer->generation;
    return 1;
}

/* These integer classes are compiler location metadata, inspected directly
   by the bytecode interpreter, not user objects participating in dispatch.
   Source-file attributes are omitted by the usual attribute copier. */
static int rt_bytecode_metadata(RTCapture *c, SEXP x)
{
    if (!c->bytecode_constants || TYPEOF(x) != INTSXP) return 0;
    SEXP cls = getAttrib(x, R_ClassSymbol);
    if (TYPEOF(cls) != STRSXP || XLENGTH(cls) != 1) return 0;
    const char *name = CHAR(STRING_ELT(cls, 0));
    return !strcmp(name, "expressionsIndex") || !strcmp(name, "srcrefsIndex") ||
           !strcmp(name, "srcref");
}

/* These value classes use the S3 methods shipped in base and stats.
   In particular, a data.frame subclass can require a package
   method or contain reference state, so check the entire class vector. */
static int rt_base_value(SEXP x)
{
    SEXP cls = getAttrib(x, R_ClassSymbol);
    int numeric = TYPEOF(x) == REALSXP || TYPEOF(x) == INTSXP;
    if (TYPEOF(cls) != STRSXP) return 0;
    if (TYPEOF(x) == VECSXP && inherits(x, "condition") &&
        (inherits(x, "error") || inherits(x, "warning")))
        return 1;
    if (XLENGTH(cls) == 2) {
        const char *first = CHAR(STRING_ELT(cls, 0)), *last = CHAR(STRING_ELT(cls, 1));
        return (TYPEOF(x) == INTSXP && !strcmp(first, "ordered") && !strcmp(last, "factor")) ||
               (TYPEOF(x) == INTSXP && !strcmp(first, "grouping") && !strcmp(last, "integer")) ||
               (numeric && !strcmp(first, "POSIXct") && !strcmp(last, "POSIXt")) ||
               (numeric && !strcmp(last, "table") &&
                (!strcmp(first, "summaryDefault") || !strcmp(first, "xtabs"))) ||
               (TYPEOF(x) == VECSXP && !strcmp(last, "lm") &&
                (!strcmp(first, "mlm") || !strcmp(first, "glm"))) ||
               (TYPEOF(x) == LANGSXP && !strcmp(first, "terms") && !strcmp(last, "formula"));
    }
    if (XLENGTH(cls) != 1) return 0;
    const char *name = CHAR(STRING_ELT(cls, 0));
    if (TYPEOF(x) == VECSXP) {
        static const char *const classes[] = {
            "data.frame", "qr", "eigen", "lm", "summary.lm", "family",
            "summary.glm", "integrate"
        };
        for (size_t i = 0; i < sizeof(classes) / sizeof(classes[0]); i++)
            if (!strcmp(name, classes[i])) return 1;
        return 0;
    }
    return (TYPEOF(x) == LANGSXP && !strcmp(name, "formula")) ||
           ((numeric || TYPEOF(x) == STRSXP) && !strcmp(name, "table")) ||
           (TYPEOF(x) == INTSXP && (!strcmp(name, "omit") || !strcmp(name, "exclude"))) ||
           (TYPEOF(x) == INTSXP && !strcmp(name, "factor")) ||
           (numeric && (!strcmp(name, "Date") || !strcmp(name, "difftime")));
}

static char *rt_alloc_scalars(RTGraph *g, RTBuffer *buffer, int type)
{
    size_t size = rt_element_size(type);
    char *data = rt_allocate(g, buffer->length, size);
    buffer->bytes = buffer->length * size;
    buffer->scalar_type = type;
    buffer->data = data;
    rt_snapshot_bytes += buffer->bytes;
    return data;
}

static const char *rt_scalar_data(RTBuffer *buffer, R_xlen_t i, size_t size)
{
    if (buffer->stride) {
        RTBuffer *part = buffer->parts[i / buffer->stride];
        i %= buffer->stride;
        buffer = part;
    }
    return (const char *) buffer->data + i * size;
}

static int rt_plain_scalar(SEXP x, int type)
{ return IS_SIMPLE_SCALAR(x, type) && !ALTREP(x) && !IS_S4_OBJECT(x); }

/* A common list input or map result is a vector of unadorned numbers.
   They have value semantics, so one flat payload suffices. Anything with
   its own metadata or reference semantics still uses the identity map. */
static int rt_capture_scalars(RTGraph *g, RTNode *n, SEXP list)
{
    const SEXP *items = VECTOR_PTR_RO(list);
    int type = TYPEOF(items[0]);
    if (!rt_atomic_type(type)) return 0;
    for (size_t i = 0; i < n->length; i++)
        if (!rt_plain_scalar(items[i], type)) return 0;
    size_t size = rt_element_size(type);
    char *data = rt_alloc_scalars(g, rt_new_buffer(g, n), type);
    for (size_t i = 0; i < n->length; i++)
        memcpy(data + i * size, DATAPTR_RO(items[i]), size);
    return 1;
}

/* An unaudited package can mutate an extracted scalar through its own
   pointer. Check only the populated pages before forwarding the immutable
   payload. A changed element requires capturing the current R values. */
static int rt_capture_list_view(RTCapture *c, RTNode *n, SEXP x)
{
    if (!R_altrep_inherits(x, rt_list) || rt_local(x) != R_NilValue) return 0;
    RTBuffer *buffer = rt_buffer(x);
    SEXP cache = R_altrep_data2(x);
    if (!R_thread_worker && cache != R_NilValue) {
        size_t size = rt_element_size(buffer->scalar_type);
        for (R_xlen_t i = 0; i < XLENGTH(cache); i++) {
            SEXP page = VECTOR_ELT(cache, i);
            if (page == R_NilValue) continue;
            for (R_xlen_t j = 0; j < XLENGTH(page); j++) {
                SEXP value = VECTOR_ELT(page, j);
                R_xlen_t at = i * RT_CACHE_PAGE + j;
                if (value != R_NilValue &&
                    (!rt_plain_scalar(value, buffer->scalar_type) ||
                     memcmp(DATAPTR_RO(value), rt_scalar_data(buffer, at, size), size)))
                    return 0;
            }
        }
    }
    if (c->shared) {
        rt_retain(buffer);
        n->buffer = buffer;
        c->graph->shared_bytes += buffer->bytes;
    } else {
        RTBuffer *copy = rt_new_buffer(c->graph, n);
        char *data = rt_alloc_scalars(c->graph, copy, buffer->scalar_type);
        if (!buffer->stride) memcpy(data, buffer->data, buffer->bytes);
        for (R_xlen_t i = 0; i < rt_part_count(buffer); i++) {
            RTBuffer *part = buffer->parts[i];
            memcpy(data, part->data, part->bytes);
            data += part->bytes;
        }
    }
    return 1;
}

static size_t rt_capture_instructions(RTCapture *c, SEXP bytes)
{
    if (TYPEOF(bytes) != INTSXP)
        error("invalid decoded bytecode in thread snapshot");
    size_t len = (size_t)XLENGTH(bytes);
    size_t id = rt_new_node(c, INTSXP);
    RTNode *n = c->graph->nodes + id;
    n->length = len;
    n->bytes = len * sizeof(int);
    n->payload = rt_allocate(c->graph, len, sizeof(int));
    if (n->bytes) memcpy((void *)n->payload, INTEGER(bytes), n->bytes);
    /* Do not put this temporary R object in the identity map: it may be
       collected and its address reused before capture finishes. */
    return id;
}

/* An ALTREP method can return a fresh element without retaining it.
   During wait_any a host callback can also replace elements of an
   ordinary list. Keep a traced reference to each original element. */
attribute_hidden SEXP R_thread_stable_elements(SEXP x, R_xlen_t n)
{
    SEXP copy = PROTECT(allocVector(TYPEOF(x), n));
    if (TYPEOF(x) == STRSXP) {
        for (R_xlen_t i = 0; i < n; ++i)
            SET_STRING_ELT(copy, i, STRING_ELT(x, i));
    } else {
        for (R_xlen_t i = 0; i < n; ++i)
            SET_VECTOR_ELT(copy, i, VECTOR_ELT(x, i));
    }
    UNPROTECT(1);
    return copy;
}

static size_t rt_capture_node(RTCapture *c, SEXP x)
{
    if (++c->depth > 512) error("thread snapshot is too deeply nested");
    size_t id;
    int type = TYPEOF(x);
    if (OBJECT(x) && inherits(x, "NativeSymbolInfo") && c->graph->task) {
        if (rt_map_find(c, x, &id)) { c->depth--; return id; }
        const char *path, *name;
        int arity = R_thread_describe_call(x, &path, &name);
        if (arity >= 0) {
            id = rt_new_node(c, RT_NATIVE_CALL);
            rt_map_insert(c, x, id);
            RTGraph *g = c->graph;
            g->nodes[id].text = rt_string(g, path, strlen(path));
            g->nodes[id].b = arity;
            size_t symbol = rt_capture_node(c, install(name));
            g->nodes[id].a = symbol;
            c->depth--;
            return id;
        }
    }
    if (type == EXTPTRSXP && c->graph->task) {
        if (rt_map_find(c, x, &id)) { c->depth--; return id; }
        RTTask *parent = R_thread_future(x);
        if (parent) {
            /* A later ALTREP element can reenter R and remove the
               original binding. Keep the handle until publication. */
            REPROTECT(c->temporaries = CONS(x, c->temporaries),
                      c->temporary_index);
            RTGraph *g = c->graph;
            id = rt_new_node(c, RT_FUTURE);
            rt_map_insert(c, x, id);
            RTDependency *edge = rt_allocate(g, 1, sizeof(*edge));
            g->nodes[id].payload = edge;
            edge->parent = parent;
            edge->next = g->dependencies;
            g->dependencies = edge;
            c->depth--;
            return id;
        }
    }
    if (type == EXTPTRSXP || (OBJECT(x) && inherits(x, "NativeSymbolInfo")))
        error("thread capture does not support external pointers");
    int metadata = OBJECT(x) && rt_bytecode_metadata(c, x);
    if (OBJECT(x) && !metadata && !rt_base_value(x))
        error("thread capture does not support this object class");
    if (type == ENVSXP) {
        id = rt_capture_env(c, x, 1);
        c->depth--;
        return id;
    }
    if (rt_map_find(c, x, &id)) { c->depth--; return id; }
    if (IS_S4_OBJECT(x)) error("thread capture does not support S4 objects");
    if (x == R_MissingArg) type = RT_MISSING;
    else if (x == R_UnboundValue) type = RT_UNBOUND;
    else if (x == NA_STRING) type = RT_NA_STRING;
    id = rt_new_node(c, type);
    rt_map_insert(c, x, id);
    RTGraph *g = c->graph;
    g->nodes[id].object = OBJECT(x);
    if (rt_atomic_type(type)) {
        R_xlen_t len = XLENGTH(x);
        size_t size = rt_element_size(type);
        if ((uint64_t)len > SIZE_MAX / size)
            error("thread vector is too large");
        g->nodes[id].length = (size_t)len;
        g->nodes[id].bytes = (size_t)len * size;
        SEXP owner = x, storage = ALTREP(x) ? R_thread_vector_data(x, &owner) : x;
        int view = ALTREP(storage) && rt_own_altrep(storage);
        SEXP info = ALTREP(storage) && !view ?
            R_thread_sequence_info(storage) : R_NilValue;
        if (info != R_NilValue) {
            size_t sequence = rt_capture_node(c, info);
            g->nodes[id].a = sequence;
        } else if (c->shared && !metadata && view && R_altrep_data2(storage) == R_NilValue) {
            g->nodes[id].buffer = rt_buffer(storage);
            rt_retain(g->nodes[id].buffer);
            g->shared_bytes += (size_t)len * size;
        } else if (len <= 16 || metadata) {
            /* Location tables are part of the receiving interpreter's
               bytecode. Keep them local just like the opcode stream. */
            void *data = rt_allocate(g, (size_t)len, size);
            g->nodes[id].payload = data;
            rt_copy_atomic(x, data, len);
        } else if (!c->shared || (ALTREP(storage) && !view)) {
            /* A detached task must also copy views of earlier results. */
            RTBuffer *buffer = rt_new_buffer(g, g->nodes + id);
            void *data = rt_allocate(g, (size_t)len, size);
            buffer->data = data;
            rt_snapshot_bytes += buffer->bytes;
            rt_copy_atomic(x, data, len);
        } else {
            if (view) MARK_NOT_MUTABLE(owner);
            rt_borrow(g, g->nodes + id, view ? R_altrep_data2(storage) : owner);
            g->shared_bytes += (size_t)len * size;
        }
        RTBuffer *buffer = g->nodes[id].buffer;
        if (buffer && buffer->generation > g->generation)
            g->generation = buffer->generation;
    } else switch (type) {
    case NILSXP: case RT_MISSING: case RT_UNBOUND: case RT_NA_STRING:
        break;
    case CHARSXP:
        g->nodes[id].length = (size_t)LENGTH(x);
        g->nodes[id].encoding = getCharCE(x);
        g->nodes[id].text = rt_string(g, CHAR(x), (size_t)LENGTH(x));
        break;
    case SYMSXP: {
        size_t name = rt_capture_node(c, PRINTNAME(x));
        g->nodes[id].a = name;
        break;
    }
    case BUILTINSXP: case SPECIALSXP:
        g->nodes[id].text = rt_string(g, PRIMNAME(x), strlen(PRIMNAME(x)));
        break;
    case LISTSXP: case LANGSXP: case DOTSXP: {
        size_t a = rt_capture_node(c, CAR(x));
        size_t b = rt_capture_node(c, CDR(x));
        size_t tag = rt_capture_node(c, TAG(x));
        g->nodes[id].a = a; g->nodes[id].b = b; g->nodes[id].c = tag;
        break;
    }
    case VECSXP: case EXPRSXP: case STRSXP: {
        R_xlen_t len = XLENGTH(x);
        g->nodes[id].length = (size_t)len;
        if (type == STRSXP && len > 16 && rt_capture_strings(c, g->nodes + id, x))
            break;
        if (type == VECSXP && ALTREP(x) && rt_capture_list_view(c, g->nodes + id, x))
            break;
        SEXP elements = x;
        if (ALTREP(x)) {
            /* The identity map outlives this recursive call. An address
               cannot be reused until the entire graph is complete. */
            elements = PROTECT(R_thread_stable_elements(x, len));
            REPROTECT(c->temporaries = CONS(elements, c->temporaries),
                      c->temporary_index);
            UNPROTECT(1);
        }
        if (type == VECSXP && len > 16 &&
            rt_capture_scalars(g, g->nodes + id, elements)) break;
        g->nodes[id].elements = rt_allocate(g, (size_t)len, sizeof(size_t));
        for (R_xlen_t i = 0; i < len; i++) {
            SEXP element = type == STRSXP ? STRING_ELT(elements, i) : VECTOR_ELT(elements, i);
            size_t child = rt_capture_node(c, element);
            g->nodes[id].elements[i] = child;
        }
        break;
    }
    case BCODESXP: {
        if (!R_BCVersionOK(x))
            error("thread capture requires bytecode for this R release");
        /* Threaded opcode labels are addresses in the owner's link map.
           Decode into portable integer opcodes and re-encode in the receiver. */
        SEXP bytes = PROTECT(R_bcDecode(BCODE_CODE(x)));
        size_t code = rt_capture_instructions(c, bytes);
        c->bytecode_constants++;
        size_t constants = rt_capture_node(c, BCODE_CONSTS(x));
        c->bytecode_constants--;
        size_t expression = rt_capture_node(c, BCODE_EXPR(x));
        g->nodes[id].a = code;
        g->nodes[id].b = constants;
        g->nodes[id].c = expression;
        UNPROTECT(1);
        break;
    }
    case CLOSXP: {
        SEXP body = R_ClosureExpr(x);
        size_t formals = rt_capture_node(c, FORMALS(x));
        size_t code = rt_capture_node(c, BODY(x));
        size_t env = rt_capture_env(c, CLOENV(x), 0);
        g->nodes[id].a = formals; g->nodes[id].b = code; g->nodes[id].c = env;
        if (g->nodes[env].type == RT_NAMESPACE) break;
        RTBound bound = { FORMALS(x), R_NilValue, NULL, NULL, 0 };
        rt_collect_assignments(body, &bound, 0);
        for (SEXP p = FORMALS(x); p != R_NilValue; p = CDR(p))
            if (CAR(p) != R_MissingArg) rt_scan(c, CAR(p), CLOENV(x), &bound);
        rt_scan(c, body, CLOENV(x), &bound);
        break;
    }
    case PROMSXP: {
        if (PRSEEN(x)) error("cannot capture a promise while it is being evaluated");
        SEXP code = PREXPR(x);
        int forced = PRVALUE(x) != R_UnboundValue;
        if (!forced && rt_lazyload_call(code))
            error("thread capture cannot import a lazy package binding; force it first");
        size_t a = rt_capture_node(c, PRCODE(x));
        size_t b = forced ? 0 : rt_capture_env(c, PRENV(x), 0);
        size_t val = rt_capture_node(c, PRVALUE(x));
        g->nodes[id].a = a; g->nodes[id].b = b; g->nodes[id].c = val;
        if (!forced) {
            RTBound bound = { R_NilValue, R_NilValue, NULL, NULL, 0 };
            rt_collect_assignments(code, &bound, 0);
            rt_scan(c, code, PRENV(x), &bound);
        }
        break;
    }
    case WEAKREFSXP:
        error("thread capture does not support weak references");
        break;
    default:
        error("thread capture does not support R type '%s'", type2char(type));
    }
    if (type != CHARSXP && type != SYMSXP && type < RT_BASE_ENV) {
        size_t attributes = rt_capture_attributes(c, x);
        g->nodes[id].attr = attributes;
    }
    c->depth--;
    return id;
}

static SEXP rt_capture_body(void *data)
{
    RTCapture *c = data;
    PROTECT(c->value);
    PROTECT(c->environment);
    PROTECT_WITH_INDEX(c->temporaries = R_NilValue, &c->temporary_index);
    for (int i = 0; i < RT_NAMESPACES; ++i)
        c->namespaces[i] = findVarInFrame(R_NamespaceRegistry, install(rt_namespaces[i]));
    /* Node zero is always the local nil sentinel; default edge fields are nil. */
    rt_capture_node(c, R_NilValue);
    if (c->graph->task) {
        c->graph->environment = rt_capture_env(c, c->environment, 0);
        RTBound bound = { R_NilValue, R_NilValue, NULL, NULL, 0 };
        rt_collect_assignments(c->value, &bound, 0);
        rt_scan(c, c->value, c->environment, &bound);
        SEXP code = PROTECT(R_thread_prepare_expression(c->value, c->environment));
        c->graph->root = rt_capture_node(c, code);
        c->graph->values = rt_capture_node(c, c->values);
        if (c->graph->dependencies)
            c->graph->held_results = R_thread_hold_results(c->graph->dependencies);
        UNPROTECT(1);
    } else c->graph->root = rt_capture_node(c, c->value);
    c->succeeded = 1;
    UNPROTECT(3);
    return R_NilValue;
}

static void rt_capture_cleanup(void *data)
{
    RTCapture *c = data;
    free(c->map);
    c->map = NULL;
    if (!c->succeeded) {
        rt_destroy_graph(&c->graph->release);
        c->graph = NULL;
    }
}

static RTGraph *rt_capture(SEXP value, SEXP environment, int task, int shared,
                           SEXP values)
{
    RTGraph *g = calloc(1, sizeof(*g));
    if (!g) error("cannot allocate thread graph");
    g->release.origin = rt_origin;
    g->release.destroy = rt_destroy_graph;
    g->task = task;
    g->references = 1;
    g->descriptor_bytes = sizeof(*g);
    RTCapture capture;
    memset(&capture, 0, sizeof(capture));
    capture.graph = g;
    capture.shared = shared;
    capture.value = value;
    capture.environment = environment;
    capture.values = values;
    R_ExecWithCleanup(rt_capture_body, &capture, rt_capture_cleanup, &capture);
    return capture.graph;
}

attribute_hidden RTGraph *R_thread_capture(SEXP expr, SEXP env, int shared,
                                         SEXP values)
{
    if (TYPEOF(env) != ENVSXP) error("thread capture requires an environment");
    return rt_capture(expr, env, 1, shared, values);
}

attribute_hidden RTGraph *R_thread_capture_value(SEXP value)
{ return rt_capture(value, R_NilValue, 0, 1, R_NilValue); }

static RTBuffer *rt_buffer(SEXP x)
{
    SEXP ptr = R_altrep_data1(x);
    if (R_thread_worker && R_ExternalPtrTag(ptr) != rt_task)
        error("expired thread input view");
    RTBuffer *buffer = R_ExternalPtrAddr(ptr);
    if (!buffer) error("released thread vector lease");
    return buffer;
}

static void rt_lease_finalizer(SEXP ptr)
{
    RTBuffer *buffer = R_ExternalPtrAddr(ptr);
    if (!buffer) return;
    R_ClearExternalPtr(ptr);
    rt_drop(buffer);
}

/* Batches arrive in completion order, but mtlapply stores them in input
   order. Adopt packed results without copying their scalar payloads.
   Other batches contain ordinary local references, including NULLs. */
SEXP attribute_hidden do_thread_combine(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP parts = CAR(args), labels = CADR(args);
    R_xlen_t count = XLENGTH(parts), length = 0;
    int type = 0;
    for (R_xlen_t i = 0; i < count; i++) {
        SEXP part = VECTOR_ELT(parts, i);
        if (TYPEOF(part) != VECSXP || XLENGTH(part) > R_XLEN_T_MAX - length)
            error("invalid native thread map result");
        length += XLENGTH(part);
        int packed = ALTREP(part) && R_altrep_inherits(part, rt_list) &&
            R_altrep_data2(part) == R_NilValue ? rt_buffer(part)->scalar_type : 0;
        if (!i) type = packed;
        else if (type != packed) type = 0;
    }
    SEXP result;
    if (type) {
        SEXP ptr = PROTECT(R_MakeExternalPtr(NULL, R_NilValue, R_NilValue));
        R_RegisterCFinalizerEx(ptr, rt_lease_finalizer, TRUE);
        RTBuffer *buffer = rt_alloc_buffer(NULL, length, count);
        R_SetExternalPtrAddr(ptr, buffer);
        buffer->scalar_type = type;
        for (R_xlen_t i = 0; i < count; i++) {
            RTBuffer *part = rt_buffer(VECTOR_ELT(parts, i));
            rt_retain(part);
            buffer->parts[i] = part;
            buffer->bytes += part->bytes;
        }
        buffer->stride = buffer->parts[0]->length;
        result = R_new_altrep(rt_list, ptr, R_NilValue);
        UNPROTECT(1);
    } else {
        result = PROTECT(allocVector(VECSXP, length));
        R_xlen_t at = 0;
        for (R_xlen_t i = 0; i < count; i++) {
            SEXP part = VECTOR_ELT(parts, i);
            R_xlen_t n = XLENGTH(part);
            for (R_xlen_t j = 0; j < n; j++)
                SET_VECTOR_ELT(result, at++, VECTOR_ELT(part, j));
        }
        UNPROTECT(1);
    }
    PROTECT(result);
    if (labels != R_NilValue) setAttrib(result, R_NamesSymbol, labels);
    UNPROTECT(1);
    return result;
}

/* Materialization clears data1. Until then, data2 may contain a partial
   element cache, never the mutable backing vector. */
static SEXP rt_local(SEXP x)
{
    return R_altrep_data1(x) == R_NilValue ? R_altrep_data2(x) : R_NilValue;
}

static R_xlen_t rt_length(SEXP x)
{
    SEXP local = rt_local(x);
    return local == R_NilValue ? rt_buffer(x)->length : XLENGTH(local);
}

static const void *rt_read_data(SEXP x)
{
    SEXP local = R_altrep_data2(x);
    return local == R_NilValue ? rt_buffer(x)->data : DATAPTR_RO(local);
}

/* An Elt or Get_region call consumes its pointer before returning. A
   Dataptr caller can keep it across a nested R evaluation. Record that
   fact until the evaluator that dispatched the caller regains control. */
static const void *rt_expose_data(SEXP x)
{
    /* The outermost borrow dominates nested calls. A tryCatch inside the
       borrowing routine must keep the pointer live. A jump past that
       routine releases it even when normal evaluator cleanup is skipped. */
    if (rt_task && !R_thread_pointer_owner &&
        R_altrep_data2(x) == R_NilValue && rt_buffer(x)->generation)
        R_thread_pointer_owner = R_thread_native_parent ?
            R_thread_native_parent->context : R_GlobalContext;
    return rt_read_data(x);
}

static void *rt_dataptr(SEXP x, Rboolean writable)
{
    /* An unaudited native caller may keep the first pointer and then
       request write access. Give it a stable, private address from the
       outset. Audited worker code uses read-only pointers as declared. */
    if (!writable && (R_thread_worker || !R_thread_native_parent))
        return (void *)rt_expose_data(x);
    SEXP local = R_altrep_data2(x);
    if (local == R_NilValue) {
        RTBuffer *buffer = rt_buffer(x);
        PROTECT(x);
        local = PROTECT(allocVector(TYPEOF(x), buffer->length));
        memcpy(DATAPTR_RW(local), buffer->data, buffer->bytes);
        if (rt_task) rt_worker_copy_bytes += buffer->bytes;
        R_set_altrep_data2(x, local);
        R_set_altrep_data1(x, R_NilValue);
        UNPROTECT(2);
    }
    return DATAPTR_RW(local);
}

static const void *rt_dataptr_or_null(SEXP x)
{
    if (!R_thread_worker && R_thread_native_parent && R_altrep_data2(x) == R_NilValue)
        return NULL;
    return rt_expose_data(x);
}

static SEXP rt_duplicate(SEXP x, Rboolean deep)
{
    /* The external pointer owns one immutable lease and can be shared by
       multiple headers. Writable access replaces only that header's data.
       Let R copy attributes and handle already materialized vectors. */
    if (rt_local(x) != R_NilValue) return NULL;
    R_altrep_class_t cls = R_SUBTYPE_INIT(ALTREP_CLASS(x));
    return R_new_altrep(cls, R_altrep_data1(x), R_altrep_data2(x));
}

/* Sparse readers need only the pages they touch. The directory and all
   its pages are ordinary vectors traced by the receiving collector. */
static SEXP rt_page_directory(R_xlen_t n)
{ return allocVector(VECSXP, (n + RT_CACHE_PAGE - 1) / RT_CACHE_PAGE); }

static SEXP rt_page(SEXP cache, R_xlen_t n, R_xlen_t i)
{
    R_xlen_t index = i / RT_CACHE_PAGE;
    SEXP page = VECTOR_ELT(cache, index);
    if (page == R_NilValue) {
        R_xlen_t left = n - index * RT_CACHE_PAGE;
        page = allocVector(VECSXP, left < RT_CACHE_PAGE ? left : RT_CACHE_PAGE);
        SET_VECTOR_ELT(cache, index, page);
    }
    return page;
}

static SEXP rt_element_page(SEXP x, R_xlen_t n, R_xlen_t i)
{
    SEXP cache = R_altrep_data2(x);
    if (cache == R_NilValue) {
        cache = rt_page_directory(n);
        R_set_altrep_data2(x, cache);
    }
    return rt_page(cache, n, i);
}

static SEXP rt_string_elt(SEXP x, R_xlen_t i)
{
    SEXP local = rt_local(x);
    if (local != R_NilValue) return STRING_ELT(local, i);
    RTStrings *strings = rt_buffer(x)->strings;
    size_t id = strings->index[i];
    RTString *s = strings->values + id;
    if (!s->data) return NA_STRING;
    SEXP page = rt_element_page(x, strings->count, id);
    R_xlen_t offset = id % RT_CACHE_PAGE;
    SEXP value = VECTOR_ELT(page, offset);
    if (value == R_NilValue) {
        value = mkCharLenCE(s->data, s->length, s->encoding);
        SET_VECTOR_ELT(page, offset, value);
    }
    return value;
}

static SEXP rt_list_elt(SEXP x, R_xlen_t i)
{
    SEXP local = rt_local(x);
    if (local != R_NilValue) return VECTOR_ELT(local, i);
    RTBuffer *buffer = rt_buffer(x);
    SEXP page = rt_element_page(x, buffer->length, i);
    R_xlen_t offset = i % RT_CACHE_PAGE;
    SEXP value = VECTOR_ELT(page, offset);
    if (value == R_NilValue) {
        size_t size = rt_element_size(buffer->scalar_type);
        value = allocVector(buffer->scalar_type, 1);
        memcpy(DATAPTR_RW(value), rt_scalar_data(buffer, i, size), size);
        SET_VECTOR_ELT(page, offset, value);
    }
    return value;
}

static SEXP rt_materialize_elements(SEXP x)
{
    SEXP local = rt_local(x);
    if (local == R_NilValue) {
        R_xlen_t n = rt_length(x);
        PROTECT(x);
        local = PROTECT(allocVector(TYPEOF(x), n));
        if (TYPEOF(x) == STRSXP) {
            for (R_xlen_t i = 0; i < n; i++)
                SET_STRING_ELT(local, i, rt_string_elt(x, i));
        } else {
            for (R_xlen_t i = 0; i < n; i++)
                SET_VECTOR_ELT(local, i, rt_list_elt(x, i));
        }
        if (rt_task) rt_worker_copy_bytes += n * sizeof(SEXP);
        R_set_altrep_data2(x, local);
        R_set_altrep_data1(x, R_NilValue);
        UNPROTECT(2);
    }
    return local;
}

static void *rt_elements_dataptr(SEXP x, Rboolean writable)
{ return (void *)DATAPTR_RO(rt_materialize_elements(x)); }

static const void *rt_elements_dataptr_or_null(SEXP x)
{
    SEXP local = rt_local(x);
    return local == R_NilValue ? NULL : DATAPTR_RO(local);
}

static void rt_string_set_elt(SEXP x, R_xlen_t i, SEXP value)
{ SET_STRING_ELT(rt_materialize_elements(x), i, value); }

static void rt_list_set_elt(SEXP x, R_xlen_t i, SEXP value)
{ SET_VECTOR_ELT(rt_materialize_elements(x), i, value); }

static int rt_integer_elt(SEXP x, R_xlen_t i)
{ return ((const int *)rt_read_data(x))[i]; }
static double rt_real_elt(SEXP x, R_xlen_t i)
{ return ((const double *)rt_read_data(x))[i]; }
static Rbyte rt_raw_elt(SEXP x, R_xlen_t i)
{ return ((const Rbyte *)rt_read_data(x))[i]; }
static Rcomplex rt_complex_elt(SEXP x, R_xlen_t i)
{ return ((const Rcomplex *)rt_read_data(x))[i]; }

#define RT_REGION(name, type) \
static R_xlen_t name(SEXP x, R_xlen_t i, R_xlen_t n, type *buffer) \
{ \
    R_xlen_t len = rt_length(x); \
    if (i < 0 || i >= len || n <= 0) return 0; \
    if (n > len - i) n = len - i; \
    memcpy(buffer, (const type *)rt_read_data(x) + i, (size_t)n * sizeof(type)); \
    return n; \
}
RT_REGION(rt_integer_region, int)
RT_REGION(rt_real_region, double)
RT_REGION(rt_raw_region, Rbyte)
RT_REGION(rt_complex_region, Rcomplex)

static void rt_common_methods(R_altrep_class_t cls, int elements)
{
    R_set_altrep_Length_method(cls, rt_length);
    R_set_altrep_Duplicate_method(cls, rt_duplicate);
    R_set_altvec_Dataptr_method(cls, elements ? rt_elements_dataptr : rt_dataptr);
    R_set_altvec_Dataptr_or_null_method(cls, elements ? rt_elements_dataptr_or_null : rt_dataptr_or_null);
    R_thread_trust_altrep_class(R_SEXP(cls));
}

attribute_hidden void R_thread_bridge_init(RTEnqueue enqueue, void *origin)
{
    rt_enqueue = enqueue;
    rt_origin = origin;
    rt_integer = R_make_altinteger_class("thread_integer", "base", NULL);
    rt_real = R_make_altreal_class("thread_real", "base", NULL);
    rt_logical = R_make_altlogical_class("thread_logical", "base", NULL);
    rt_raw = R_make_altraw_class("thread_raw", "base", NULL);
    rt_complex = R_make_altcomplex_class("thread_complex", "base", NULL);
    rt_character = R_make_altstring_class("thread_character", "base", NULL);
    rt_list = R_make_altlist_class("thread_list", "base", NULL);
    R_set_altstring_Elt_method(rt_character, rt_string_elt);
    R_set_altstring_Set_elt_method(rt_character, rt_string_set_elt);
    R_set_altlist_Elt_method(rt_list, rt_list_elt);
    R_set_altlist_Set_elt_method(rt_list, rt_list_set_elt);
    R_set_altinteger_Elt_method(rt_integer, rt_integer_elt);
    R_set_altinteger_Get_region_method(rt_integer, rt_integer_region);
    R_set_altreal_Elt_method(rt_real, rt_real_elt);
    R_set_altreal_Get_region_method(rt_real, rt_real_region);
    R_set_altlogical_Elt_method(rt_logical, rt_integer_elt);
    R_set_altlogical_Get_region_method(rt_logical, rt_integer_region);
    R_set_altraw_Elt_method(rt_raw, rt_raw_elt);
    R_set_altraw_Get_region_method(rt_raw, rt_raw_region);
    R_set_altcomplex_Elt_method(rt_complex, rt_complex_elt);
    R_set_altcomplex_Get_region_method(rt_complex, rt_complex_region);
    /* Method setters revoke trust. Install common methods and register
       the completed classes only after their type-specific methods. */
    rt_common_methods(rt_integer, 0); rt_common_methods(rt_real, 0);
    rt_common_methods(rt_logical, 0); rt_common_methods(rt_raw, 0);
    rt_common_methods(rt_complex, 0);
    rt_common_methods(rt_character, 1); rt_common_methods(rt_list, 1);
    R_thread_trust_finalizer(rt_lease_finalizer);
}

static SEXP rt_restore_vector(RTRestore *r, size_t id)
{
    RTNode *n = r->graph->nodes + id;
    if (n->a) return R_thread_make_sequence(n->type, rt_restore_node(r, n->a));
    if (!n->buffer) {
        SEXP value = allocVector(n->type, (R_xlen_t)n->length);
        if (n->bytes) memcpy(DATAPTR_RW(value), n->payload, n->bytes);
        return value;
    }
    /* The scheduler holds the input and dependency graphs through capture
       of the result. Only the main interpreter can keep a restored header
       beyond that interval. A forwarded result acquires its own reference
       in rt_capture_node, even when it goes straight to a continuation. */
    SEXP ptr = PROTECT(R_MakeExternalPtr(NULL, rt_task ? rt_task : R_NilValue,
                                         R_NilValue));
    if (!R_thread_worker) {
        R_RegisterCFinalizerEx(ptr, rt_lease_finalizer, TRUE);
        rt_retain(n->buffer);
    }
    R_SetExternalPtrAddr(ptr, n->buffer);
    R_altrep_class_t cls = n->type == INTSXP ? rt_integer :
        n->type == REALSXP ? rt_real : n->type == LGLSXP ? rt_logical :
        n->type == RAWSXP ? rt_raw : n->type == STRSXP ? rt_character :
        n->type == VECSXP ? rt_list : rt_complex;
    SEXP result = R_new_altrep(cls, ptr, R_NilValue);
    UNPROTECT(1);
    return result;
}

static void rt_restore_list(RTRestore *r, RTNode *n, SEXP values, size_t start)
{
    size_t count = (size_t)XLENGTH(values);
    for (size_t i = 0; i < count; i++)
        SET_VECTOR_ELT(values, i, rt_restore_node(r, n->elements[start + i]));
}

/* A map batch often visits only a small fraction of the input graph.
   Keep one identity table for closures and values, paged for large
   graphs. A small task needs only a single vector. */
static SEXP rt_restore_cache(size_t n)
{ return n <= RT_CACHE_PAGE ? allocVector(VECSXP, n) : rt_page_directory(n); }

static SEXP rt_restore_page(RTRestore *r, size_t id)
{
    return r->graph->count <= RT_CACHE_PAGE ? r->cache :
        rt_page(r->cache, r->graph->count, id);
}

static SEXP rt_restore_node(RTRestore *r, size_t id)
{
    if (id >= r->graph->count) error("invalid thread snapshot edge");
    if (++r->depth > 512) error("thread restore is too deeply nested");
    SEXP page = rt_restore_page(r, id);
    SEXP result = VECTOR_ELT(page, id % RT_CACHE_PAGE);
    RTNode *n = r->graph->nodes + id;
    if (result != R_NilValue || n->type == NILSXP) {
        r->depth--; return result;
    }
    if (rt_atomic_type(n->type) || n->buffer) result = rt_restore_vector(r, id);
    else switch (n->type) {
    case RT_BASE_ENV: result = R_BaseEnv; break;
    case RT_FUTURE: {
        /* Node indices fit in an integer under the snapshot size limit.
           Keep the scheduler's pointers out of the R handle. */
        SEXP key = PROTECT(ScalarInteger((int)id));
        result = PROTECT(R_MakeExternalPtr(NULL, rt_task, key));
        SEXP klass = PROTECT(mkString("thread_future"));
        classgets(result, klass);
        UNPROTECT(3);
        break;
    }
    case RT_NATIVE_CALL: {
        SEXP name = rt_restore_node(r, n->a);
        result = R_thread_import_call(n->text, CHAR(PRINTNAME(name)), (int)n->b);
        break;
    }
    case RT_BASE_NS: result = R_BaseNamespace; break;
    case RT_NAMESPACE:
        result = findVarInFrame(R_NamespaceRegistry, install(rt_namespaces[n->a]));
        if (result == R_UnboundValue)
            error("namespace '%s' is not loaded", rt_namespaces[n->a]);
        if (n->b) result = eval(rt_restore_node(r, n->b), result);
        break;
    case RT_EMPTY_ENV: result = R_EmptyEnv; break;
    case RT_MISSING: result = R_MissingArg; break;
    case RT_UNBOUND: result = R_UnboundValue; break;
    case RT_NA_STRING: result = NA_STRING; break;
    case CHARSXP:
        if (n->length > INT_MAX) error("thread string is too long");
        result = mkCharLenCE(n->text, (int)n->length, (cetype_t)n->encoding);
        break;
    case SYMSXP:
        result = installChar(rt_restore_node(r, n->a));
        break;
    case BUILTINSXP: case SPECIALSXP:
        result = R_Primitive(n->text);
        if (result == R_NilValue) error("unknown primitive in thread snapshot");
        break;
    case ENVSXP: result = R_NewEnv(R_EmptyEnv, TRUE, 29); break;
    case LISTSXP: case LANGSXP: case DOTSXP:
    case CLOSXP: case PROMSXP: case BCODESXP:
        result = allocSExp(n->type); break;
    case VECSXP: case EXPRSXP: case STRSXP:
        result = allocVector(n->type, (R_xlen_t)n->length); break;
    default: error("invalid node type in thread snapshot");
    }
    SET_VECTOR_ELT(page, id % RT_CACHE_PAGE, result);
    switch (n->type) {
    case ENVSXP:
        SET_ENCLOS(result, rt_restore_node(r, n->a));
        for (size_t i = 0; i < n->nbindings; i++) {
            RTBinding *b = n->bindings + i;
            SEXP name = rt_restore_node(r, b->name);
            SEXP value = rt_restore_node(r, b->value);
            defineVar(name, value, result);
            if (b->missing) {
                R_varloc_t loc = R_findVarLocInFrame(result, name);
                SET_MISSING(loc.cell, b->missing);
            }
            if (!r->graph->task && b->locked) R_LockBinding(name, result);
        }
        break;
    case LISTSXP: case LANGSXP: case DOTSXP:
        SETCAR(result, rt_restore_node(r, n->a));
        SETCDR(result, rt_restore_node(r, n->b));
        SET_TAG(result, rt_restore_node(r, n->c));
        break;
    case CLOSXP:
        SET_FORMALS(result, rt_restore_node(r, n->a));
        SET_BODY(result, rt_restore_node(r, n->b));
        SET_CLOENV(result, rt_restore_node(r, n->c));
        break;
    case PROMSXP:
        SET_PRCODE(result, rt_restore_node(r, n->a));
        SET_PRENV(result, rt_restore_node(r, n->b));
        SET_PRVALUE(result, rt_restore_node(r, n->c));
        SET_PRSEEN(result, 0);
        break;
    case BCODESXP: {
        SEXP bytes = rt_restore_node(r, n->a);
        SETCAR(result, R_bcEncode(bytes));
        SETCDR(result, rt_restore_node(r, n->b));
        SET_TAG(result, rt_restore_node(r, n->c));
        R_registerBC(bytes, result);
        break;
    }
    case STRSXP:
        if (n->buffer) break;
        for (size_t i = 0; i < n->length; i++)
            SET_STRING_ELT(result, (R_xlen_t)i, rt_restore_node(r, n->elements[i]));
        break;
    case VECSXP: case EXPRSXP:
        if (!n->buffer) rt_restore_list(r, n, result, 0);
        break;
    }
    if (n->attr) SET_ATTRIB(result, rt_restore_node(r, n->attr));
    if (n->object) SET_OBJECT(result, 1);
    /* All bindings and attributes of this frame are now complete, even
       if a child referred back to it through the identity table. */
    if (n->type == ENVSXP) {
        if (r->graph->task) R_thread_freeze_frame(result);
        else if (n->lock_env) R_LockEnvironment(result, FALSE);
    }
    r->depth--;
    return result;
}

/* Every dependency has succeeded before dispatch. Keep its graph index
   for selection, even after the first wait caches the local result. */
attribute_hidden RTTask *R_thread_captured_future(SEXP future, SEXP *value)
{
    if (!rt_task || TYPEOF(future) != EXTPTRSXP || R_ExternalPtrTag(future) != rt_task)
        error("expected a captured native thread future");
    SEXP ref = R_ExternalPtrProtected(future);
    bool cached = TYPEOF(ref) == LISTSXP;
    SEXP key = cached ? CAR(ref) : ref;
    RTDependency *edge = rt_input->nodes[INTEGER(key)[0]].payload;
    if (value) {
        if (!cached) {
            SEXP box = PROTECT(R_thread_restore_value(edge->result));
            ref = PROTECT(CONS(key, box));
            R_SetExternalPtrProtected(future, ref);
            UNPROTECT(2);
        }
        *value = CDR(ref);
    }
    return edge->parent;
}

static void rt_restore_imports(RTRestore *r)
{
    for (RTImport *p = r->graph->imports; p; p = p->next) {
        SEXP pkg = rt_restore_node(r, p->package);
        SEXP name = rt_restore_node(r, p->name);
        SEXP table = findVarInFrame(rt_task, pkg);
        if (table == R_UnboundValue) {
            table = PROTECT(R_NewEnv(R_EmptyEnv, TRUE, 9));
            defineVar(pkg, table, rt_task);
            UNPROTECT(1);
        }
        defineVar(name, rt_restore_node(r, p->value), table);
    }
}

/* Atomic vectors and packed lists have indexable views. For general
   lists restore only this range, using the closure's cache so aliased
   elements and free variables retain their identity. */
static void rt_restore_slice(RTRestore *r, RTSlice slice, SEXP env)
{
    size_t id = r->graph->values;
    RTNode *n = r->graph->nodes + id;
    SEXP values;
    if (!n->buffer && (n->type == VECSXP || n->type == EXPRSXP)) {
        if ((size_t)(slice.offset + slice.count) > n->length)
            error("list length changed during thread capture");
        values = PROTECT(allocVector(n->type, slice.count));
        rt_restore_list(r, n, values, slice.offset);
        slice.offset = 0;
    } else values = PROTECT(rt_restore_node(r, id));
    defineVar(install(".thread_values"), values, env);
    SEXP offset = PROTECT(ScalarReal((double)slice.offset));
    SEXP count = PROTECT(ScalarReal((double)slice.count));
    defineVar(install(".thread_offset"), offset, env);
    defineVar(install(".thread_count"), count, env);
    UNPROTECT(3);
}

attribute_hidden void R_thread_restore_task(RTGraph *g, RTSlice slice,
                                           SEXP *expr, SEXP *env)
{
    if (!g || !g->task) error("not a thread task snapshot");
    rt_input = g;
    SEXP cache = PROTECT(rt_restore_cache(g->count));
    RTRestore restore = { g, cache, 0 };
    SEXP code = rt_restore_node(&restore, g->root);
    SEXP parent = rt_restore_node(&restore, g->environment);
    SEXP scope = PROTECT(R_NewEnv(parent, TRUE, 29));
    if (slice.count) rt_restore_slice(&restore, slice, scope);
    rt_restore_imports(&restore);
    if (g->global) {
        SEXP global = VECTOR_ELT(rt_restore_page(&restore, g->global), g->global % RT_CACHE_PAGE);
        if (global != R_NilValue) SET_ENCLOS(rt_task, global);
    }
    *expr = code;
    *env = scope;
    /* There is no allocation between returning and the caller's PROTECTs. */
    UNPROTECT(2);
}

attribute_hidden SEXP R_thread_restore_value(RTGraph *g)
{
    if (!g) error("missing thread result snapshot");
    SEXP cache = PROTECT(rt_restore_cache(g->count));
    RTRestore restore = { g, cache, 0 };
    SEXP result = rt_restore_node(&restore, g->root);
    if (R_thread_worker) rt_restore_imports(&restore);
    UNPROTECT(1);
    return result;
}
