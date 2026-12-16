/* Distribution setup values are reused across draws. Keep one set
   with the generator, including when a draw goes through another
   distribution (e.g. a negative binomial uses gamma and Poisson). */
#ifndef R_RNGCACHE_H
#define R_RNGCACHE_H

typedef struct {
    double beta, gamma, delta, k1, k2, olda, oldb;
} RBetaParams;

typedef struct {
    double c, fm, npq, p1, p2, p3, p4, qn;
    double xl, xll, xlr, xm, xr, psave;
    int nsave, m;
} RBinomParams;

typedef struct {
    double aa, aaa, s, s2, d, q0, b, si, c;
} RGammaParams;

typedef struct {
    int ks, n1s, n2s, m, minjx, maxjx, k, n1, n2;
    double w, lw, a, xl, xr, lamdl, lamdr, p1, p2, p3;
} RHyperParams;

typedef struct {
    int l, m;
    double b1, b2, c, c0, c1, c2, c3;
    double pp[36], p0, p, q, s, d, omega;
    double big_l, muprev, muprev2;
} RPoisParams;

typedef struct {
    RBetaParams beta;
    RBinomParams binom;
    RGammaParams gamma;
    RHyperParams hyper;
    RPoisParams pois;
} RRandomCache;

#define R_RANDOM_CACHE_INIT { \
    .beta = { .olda = -1., .oldb = -1. }, \
    .binom = { .psave = -1., .nsave = -1 }, \
    .hyper = { .ks = -1, .n1s = -1, .n2s = -1 } \
}

#ifdef MATHLIB_STANDALONE
static inline RRandomCache *R_random_cache(void)
{
    static RRandomCache cache = R_RANDOM_CACHE_INIT;
    return &cache;
}
#else
attribute_hidden RRandomCache *R_random_cache(void);
#endif
#endif
