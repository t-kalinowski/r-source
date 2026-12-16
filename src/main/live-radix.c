/* Stable radix ordering in a shared-heap interpreter.
   The session radix sorter uses global work arrays and temporarily
   stores ranks in CHARSXP headers. Keep the same key order here, but
   permute only row indices. Scratch storage unwinds with the call. */
#ifdef HAVE_CONFIG_H
# include <config.h>
#endif
#include <Defn.h>
#include <Internal.h>

static uint64_t real_key(double d, bool desc)
{
    /* As in dtwiddle(), order negatives by their inverted bits and
       positives by flipping the sign bit. Both zeros have one key. */
    uint64_t bits;
    if (desc) d = -d;
    if (d == 0) d = 0;
    memcpy(&bits, &d, sizeof(bits));
    uint64_t sign = UINT64_C(1) << 63;
    return bits ^ (bits & sign ? UINT64_MAX : sign);
}

static int numbers(SEXP x, int *rows, int n, int last, bool desc,
                   int *tmp, uint64_t *keys)
{
    const double *d = TYPEOF(x) == REALSXP ? REAL_RO(x) : NULL;
    const int *v = d ? NULL : TYPEOF(x) == LGLSXP ? LOGICAL_RO(x) : INTEGER_RO(x);
    int size = 0;
    uint64_t common = 0, diff = 0;
    for (int i = 0; i < n; i++) {
        int row = rows[i];
        uint64_t k;
        if (d ? ISNAN(d[row]) : v[row] == NA_INTEGER) {
            if (last == NA_LOGICAL) continue;
            k = last ? (d ? UINT64_MAX : UINT32_MAX) : 0;
        }
        else if (d) k = real_key(d[row], desc);
        else {
            /* INT_MIN is reserved for NA. Move that unused position
               from the beginning to the end for na.last = TRUE. */
            uint32_t u = desc ? -v[row] : v[row];
            k = (u ^ UINT32_C(0x80000000)) - (last == TRUE);
        }
        if (!size) common = k;
        diff |= common ^ k;
        keys[row] = k;
        rows[size++] = row;
    }

    /* Least significant byte first. Skip digits shared by every row. */
    int *src = rows, *dst = tmp;
    for (int shift = 0; diff; shift += 8, diff >>= 8) {
        if (!(diff & 255)) continue;
        R_CheckUserInterrupt();
        int start[257] = {0};
        for (int i = 0; i < size; i++)
            ++start[((keys[src[i]] >> shift) & 255) + 1];
        for (int b = 1; b < 256; b++) start[b] += start[b-1];
        for (int i = 0; i < size; i++) {
            int row = src[i];
            dst[start[(keys[row] >> shift) & 255]++] = row;
        }
        int *swap = src;
        src = dst;
        dst = swap;
    }
    if (src != rows) memcpy(rows, src, size * sizeof(int));
    return size;
}

/* The two outer buckets are for missing values. A zero byte ends a
   string and sorts before every other byte in ascending order. */
static int digit(SEXP s, int offset, int last, bool desc)
{
    if (s == NA_STRING) return last ? 257 : 0;
    int ch = (unsigned char) CHAR(s)[offset];
    return desc ? 256 - ch : 1 + ch;
}

typedef struct { int begin, end, offset; } Region;

static int strings(SEXP x, int *rows, int n, int last, bool desc,
                   int *tmp, Region *todo)
{
    const SEXP *s = STRING_PTR_RO(x);
    for (int i = 0; i < n; i++) {
        SEXP value = s[rows[i]];
        if (value == NA_STRING) continue;
        if (!IS_ASCII(value) && getCharCE(value) == CE_NATIVE)
            error(_("Character encoding must be UTF-8, Latin-1 or bytes"));
        break;
    }
    if (last == NA_LOGICAL) {
        int size = 0;
        for (int i = 0; i < n; i++)
            if (s[rows[i]] != NA_STRING) rows[size++] = rows[i];
        n = size;
    }
    if (n < 2) return n;

    /* Most significant byte first. Pending ranges are disjoint and
       contain at least two elements, so the stack fits in n/2 slots. */
    int top = 0;
    todo[top++] = (Region){0, n, 0};
    while (top) {
        Region r = todo[--top];
        R_CheckUserInterrupt();
        int pos[258] = {0};
        bool same = true;
        for (int i = r.begin; i < r.end; i++) {
            SEXP str = s[rows[i]];
            if (str != s[rows[r.begin]]) same = false;
            ++pos[digit(str, r.offset, last, desc)];
        }
        if (same) continue;
        int next = r.begin;
        for (int b = 0; b < 258; b++) {
            int count = pos[b];
            pos[b] = next;
            if (count > 1 && b > 0 && b < 257 && b != (desc ? 256 : 1))
                todo[top++] = (Region){next, next + count, r.offset + 1};
            next += count;
        }
        for (int i = r.begin; i < r.end; i++) {
            int row = rows[i];
            tmp[pos[digit(s[row], r.offset, last, desc)]++] = row;
        }
        memcpy(rows + r.begin, tmp + r.begin, (r.end - r.begin) * sizeof(int));
    }
    return n;
}

attribute_hidden SEXP do_radixsort(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    int last = asLogical(CAR(args));
    SEXP decreasing = CADR(args);
    if (asBool2(CADDR(args), call) || !asBool2(CADDDR(args), call))
        R_live_fail("grouping is not supported in a shared-heap worker");
    args = CDR(CDDDR(args));
    if (args == R_NilValue) return R_NilValue;
    int count = length(args);
    if (length(decreasing) != count)
        error(_("length(decreasing) must match the number of order arguments"));
    SEXP *columns = (SEXP *) R_alloc(count, sizeof(SEXP));
    int n = 0;
    for (int i = 0; i < count; i++, args = CDR(args)) {
        SEXP x = columns[i] = CAR(args);
        if (!isVector(x)) error(_("argument %d is not a vector"), i + 1);
        if (XLENGTH(x) > INT_MAX) error(_("long vectors not supported"));
        if (!i) n = LENGTH(x);
        if (LENGTH(x) != n) error(_("argument lengths differ"));
        if (LOGICAL_ELT(decreasing, i) == NA_LOGICAL)
            error(_("'decreasing' elements must be TRUE or FALSE"));
        if (TYPEOF(x) != INTSXP && TYPEOF(x) != LGLSXP &&
            TYPEOF(x) != REALSXP && TYPEOF(x) != STRSXP) {
            if (!i) error("First arg is type '%s', not yet supported", R_typeToChar(x));
            error("Arg %d is type '%s', not yet supported", i + 1, R_typeToChar(x));
        }
    }
    SEXP ans = PROTECT(allocVector(INTSXP, n));
    int *rows = INTEGER(ans), *tmp = (int *) R_alloc(n, sizeof(int));
    for (int i = 0; i < n; i++) rows[i] = i;
    /* Work on one column at a time, from the last tie-breaker to
       the primary key. Each stable pass preserves the previous order. */
    _Static_assert(sizeof(Region) <= 2 * sizeof(uint64_t), "radix workspace");
    void *work = R_alloc(n, sizeof(uint64_t));
    for (int i = count - 1; i >= 0 && n; i--) {
        bool desc = LOGICAL_ELT(decreasing, i);
        SEXP x = columns[i];
        n = TYPEOF(x) == STRSXP ? strings(x, rows, n, last, desc, tmp, work) :
            numbers(x, rows, n, last, desc, tmp, work);
    }
    bool dropped = n < LENGTH(ans);
    if (dropped) ans = PROTECT(allocVector(INTSXP, n));
    int *result = INTEGER(ans);
    for (int i = 0; i < n; i++) result[i] = rows[i] + 1;
    UNPROTECT(dropped ? 2 : 1);
    return ans;
}
