/*
 *  R : A Computer Language for Statistical Data Analysis
 *  Copyright (C) 1997--2025  The R Core Team
 *  Copyright (C) 1995, 1996  Robert Gentleman and Ross Ihaka
 *
 *  This program is free software; you can redistribute it and/or modify
 *  it under the terms of the GNU General Public License as published by
 *  the Free Software Foundation; either version 2 of the License, or
 *  (at your option) any later version.
 *
 *  This program is distributed in the hope that it will be useful,
 *  but WITHOUT ANY WARRANTY; without even the implied warranty of
 *  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *  GNU General Public License for more details.
 *
 *  You should have received a copy of the GNU General Public License
 *  along with this program; if not, a copy is available at
 *  https://www.R-project.org/Licenses/
 */


#ifdef HAVE_CONFIG_H
#include <config.h>
#endif

#include <Defn.h>
#include <Internal.h>
#include <R_ext/Random.h>

/* Normal generator is not actually set here but in ../nmath/snorm.c */
#define RNG_DEFAULT MERSENNE_TWISTER
#define N01_DEFAULT INVERSION
#define Sample_DEFAULT REJECTION


#include <R_ext/Rdynload.h>

static DL_FUNC User_unif_fun, User_unif_nseed,
	User_unif_seedloc;
typedef void (*UnifInitFun)(Int32);

UnifInitFun User_unif_init = NULL; /* some picky compilers */

DL_FUNC  User_norm_fun = NULL; /* also in ../nmath/snorm.c */

attribute_hidden double R_thread_user_norm_rand(void)
{
    R_thread_native_scope scope;
    R_thread_enter_native(&scope);
    double value = *((double *) User_norm_fun());
    R_thread_leave_native(&scope);
    return value;
}

#include "nmath2.h"
#include "rngcache.h"
static RNGtype RNG_kind = RNG_DEFAULT;
//extern N01type N01_kind; /* from ../nmath/snorm.c */
//extern double BM_norm_keep; /* ../nmath/snorm.c */
static Sampletype Sample_kind = REJECTION;

/* typedef unsigned int Int32; in Random.h */

/* .Random.seed == (RNGkind, i_seed[0],i_seed[1],..,i_seed[n_seed-1])
 * or           == (RNGkind) or missing  [--> Randomize]
 * where  RNGkind :=  RNG_kind  +  100 * N01_kind  +  10000 * Sample_kind   
 * currently in  outer(outer(0:7, 100*(0:5), "+"), 10000*(0:1), "+")
 */

typedef struct {
    RNGtype kind;
    N01type Nkind;
    char *name; /* print name */
    int n_seed; /* length of seed vector */
    Int32 *i_seed;
} RNGTAB;


static Int32 dummy[628]; // allow for optimizing compilers to read over bound

#ifdef R_LIVE_RUNTIME
#include "../library/parallel/src/rngstream.h"

attribute_hidden _Thread_local RLiveStreams *R_live_streams;
static R_CMRG_Jump jumps[8 * sizeof(R_xlen_t)];

struct RLiveRNG {
    RNGtype kind, reset_kind;
    N01type normal;
    Sampletype sample;
    double normal_keep;
    Int32 state[628];
    RRandomCache params;
};

/* Square the stream jump once per index bit at first submission. A position
   then costs one matrix-vector product for each bit set in the index,
   regardless of which worker claimed the previous position. */
static void init_jumps(void)
{
    jumps[0] = cmrg_stream;
    for (int i = 1; i < 8 * sizeof(R_xlen_t); i++) {
        const R_CMRG_Jump *prev = &jumps[i - 1];
        for (int col = 0; col < 3; col++) {
            unsigned int v[6];
            for (int j = 0; j < 6; j++)
                v[j] = (unsigned int)prev->a[j/3][j%3][col];
            cmrg_jump(prev, v);
            for (int j = 0; j < 6; j++)
                jumps[i].a[j/3][j%3][col] = v[j];
        }
    }
}

attribute_hidden void R_live_end_streams(void *data)
{
    RLiveStreams *streams = data;
    R_live_streams = streams->previous;
    free(streams->storage);
}

static struct RLiveRNG *start_stream(RNGtype kind)
{
    RLiveStreams *s = R_live_streams;
    if (!s->storage) {
        s->storage = malloc(sizeof(*s->storage));
        if (!s->storage) error("cannot allocate random stream");
    }
    s->rng = s->storage;
    s->rng->kind = s->rng->reset_kind = kind;
    s->rng->normal = N01_DEFAULT;
    s->rng->sample = Sample_DEFAULT;
    s->rng->normal_keep = 0.0;
    s->rng->params = (RRandomCache) R_RANDOM_CACHE_INIT;
    return s->rng;
}

/* Reading the global seed is an ordinary binding read. Packages that
   explicitly save, swap and restore it expect their draws to advance
   that very binding. Acquire the session on RNG use, not on inspection. */
static R_INLINE bool task_rng(void)
{
    if (!R_live_streams) return false;
    if (!R_live_streams->session_rng) return true;
    if (R_live_heap) R_live_exclusive();
    return false;
}

/* An error during a third-party draw can unwind past native resources
   that its caller still expects to release. Enforce the explicit policy
   before entering unreviewed code, including code that draws indirectly. */
attribute_hidden void R_live_check_native_rng(void)
{
    if (!R_live_streams->seed.word[0] && !R_live_streams->rng && task_rng())
        error("call set.seed() before entering an unreviewed native routine with threads.rng = 'explicit'");
}
#endif

attribute_hidden RRandomCache *R_random_cache(void)
{
    static RRandomCache cache = R_RANDOM_CACHE_INIT;
#ifdef R_LIVE_RUNTIME
    if (task_rng()) {
	if (!R_live_streams->rng) GetRNGstate();
	return &R_live_streams->rng->params;
    }
#endif
    return &cache;
}

#ifdef R_LIVE_RUNTIME
#define RNG_JOB task_rng()
#define STREAM_SEEDED (R_live_streams->rng != NULL)
#define INITIAL_KIND (R_live_streams->seed.word[0] ? LECUYER_CMRG : RNG_DEFAULT)
#define STREAM_KIND (RNG_JOB ? (STREAM_SEEDED ? R_live_streams->rng->kind : INITIAL_KIND) : RNG_kind)
#define STREAM_STATE(kind) (RNG_JOB ? R_live_streams->rng->state : RNG_Table[kind].i_seed)
#else
#define RNG_JOB false
#define STREAM_SEEDED false
#define STREAM_KIND RNG_kind
#define STREAM_STATE(kind) (RNG_Table[kind].i_seed)
#endif

static
RNGTAB RNG_Table[] =
{
/* kind Nkind	  name	           n_seed      i_seed */
    { WICHMANN_HILL,        BUGGY_KINDERMAN_RAMAGE, "Wichmann-Hill",	     3,	dummy},
    { MARSAGLIA_MULTICARRY, BUGGY_KINDERMAN_RAMAGE, "Marsaglia-MultiCarry",  2,	dummy},
    { SUPER_DUPER,          BUGGY_KINDERMAN_RAMAGE, "Super-Duper",	     2,	dummy},
    { MERSENNE_TWISTER,     BUGGY_KINDERMAN_RAMAGE, "Mersenne-Twister",  1+624,	dummy},
    { KNUTH_TAOCP,          BUGGY_KINDERMAN_RAMAGE, "Knuth-TAOCP",       1+100,	dummy},
    { USER_UNIF,            BUGGY_KINDERMAN_RAMAGE, "User-supplied",         0,	dummy},
    { KNUTH_TAOCP2,         BUGGY_KINDERMAN_RAMAGE, "Knuth-TAOCP-2002",  1+100,	dummy},
    { LECUYER_CMRG,         BUGGY_KINDERMAN_RAMAGE, "L'Ecuyer-CMRG",         6,	dummy},
};


#define d2_32	4294967296./* = (double) */
#define i2_32m1 2.328306437080797e-10/* = 1/(2^32 - 1) */
#define KT      9.31322574615479e-10 /* = 2^-30 */

#define I1 (STREAM_STATE(RNG_kind)[0])
#define I2 (STREAM_STATE(RNG_kind)[1])
#define I3 (STREAM_STATE(RNG_kind)[2])

static void Randomize(RNGtype kind);
static double MT_genrand(Int32 *);
static Int32 KT_next(void);
static void RNG_Init_R_KT(Int32);
static void RNG_Init_KT2(Int32);
#define KT_pos (RNG_Table[KNUTH_TAOCP].i_seed[100])

static double fixup(double x)
{
    /* ensure 0 and 1 are never returned */
    if(x <= 0.0) return 0.5*i2_32m1;
    if((1.0 - x) <= 0.0) return 1.0 - 0.5*i2_32m1;
    return x;
}


/* Rmath in a loaded DLL and R code share the calling task's generator,
   including the second normal retained by Box-Muller. */
attribute_hidden N01type R_thread_normal_kind(void)
{
#ifdef R_LIVE_RUNTIME
    if (RNG_JOB) return STREAM_SEEDED ? R_live_streams->rng->normal : N01_DEFAULT;
#endif
    return N01_kind;
}

attribute_hidden double *R_thread_normal_keep(void)
{
#ifdef R_LIVE_RUNTIME
    if (RNG_JOB) return &R_live_streams->rng->normal_keep;
#endif
    return &BM_norm_keep;
}

static double CMRG_genrand(Int32 *state)
{
    /* Based loosely on the GPL-ed version of
       http://www.iro.umontreal.ca/~lecuyer/myftp/streams00/c2010/RngStream.c
       but using int_least64_t, which C99 guarantees.
    */
    int k;
    int_least64_t p1, p2;

#define m1    4294967087
#define m2    4294944443
#define normc  2.328306549295727688e-10
#define a12     (int_least64_t)1403580
#define a13n    (int_least64_t)810728
#define a21     (int_least64_t)527612
#define a23n    (int_least64_t)1370589

    p1 = a12 * (unsigned int)state[1] - a13n * (unsigned int)state[0];
    /* p1 % m1 would surely do */
    k = (int) (p1 / m1);
    p1 -= k * m1;
    if (p1 < 0) p1 += m1;
    state[0] = state[1]; state[1] = state[2]; state[2] = (int) p1;

    p2 = a21 * (unsigned int)state[5] - a23n * (unsigned int)state[3];
    k = (int) (p2 / m2);
    p2 -= k * m2;
    if (p2 < 0) p2 += m2;
    state[3] = state[4]; state[4] = state[5]; state[5] = (int) p2;

    return (double)((p1 > p2) ? (p1 - p2) : (p1 - p2 + m1)) * normc;
}

static double other_unif_rand(void)
{
    double value;

    switch(RNG_kind) {

    case WICHMANN_HILL:
	I1 = I1 * 171 % 30269;
	I2 = I2 * 172 % 30307;
	I3 = I3 * 170 % 30323;
	value = I1 / 30269.0 + I2 / 30307.0 + I3 / 30323.0;
	return fixup(value - (int) value);/* in [0,1) */

    case MARSAGLIA_MULTICARRY:/* 0177777(octal) == 65535(decimal)*/
	I1= 36969*(I1 & 0177777) + (I1>>16);
	I2= 18000*(I2 & 0177777) + (I2>>16);
	return fixup(((I1 << 16)^(I2 & 0177777)) * i2_32m1); /* in [0,1) */

    case SUPER_DUPER:
	/* This is Reeds et al (1984) implementation;
	 * modified using __unsigned__	seeds instead of signed ones
	 */
	I1 ^= ((I1 >> 15) & 0377777); /* Tausworthe */
	I1 ^= I1 << 17;
	I2 *= 69069;		/* Congruential */
	return fixup((I1^I2) * i2_32m1); /* in [0,1) */

    case KNUTH_TAOCP:
    case KNUTH_TAOCP2:
	return fixup(KT_next() * KT);

    case USER_UNIF:
    {
	R_thread_native_scope scope;
	R_thread_enter_native(&scope);
	double value = *((double *) User_unif_fun());
	R_thread_leave_native(&scope);
	return value;
    }

    case LECUYER_CMRG:
	return CMRG_genrand(STREAM_STATE(LECUYER_CMRG));
    default:
	error(_("unif_rand: unimplemented RNG kind %d"), RNG_kind);
	return -1.;
    }
}

double unif_rand(void)
{
    Int32 *mt;

#ifdef R_LIVE_RUNTIME
    /* Rmath and registered code enter the exported function. Use the
       same job stream here and in worker calls such as sample.int().
       do_setseed admits only these two generators on a worker. */
    if (RNG_JOB) {
	if (!STREAM_SEEDED) GetRNGstate();
	struct RLiveRNG *rng = R_live_streams->rng;
	if (rng->kind == LECUYER_CMRG) return CMRG_genrand(rng->state);
	mt = rng->state;
    }
    else
#endif
    {
	if (RNG_kind != MERSENNE_TWISTER) return other_unif_rand();
	mt = STREAM_STATE(MERSENNE_TWISTER);
    }
    return fixup(MT_genrand(mt));
}

/* we must mask global variable here, as I1-I3 hide RNG_kind
   and we want the argument */
static void FixupSeeds(RNGtype RNG_kind, int initial)
{
/* Depending on RNG, set 0 values to non-0, etc. */

    int j, notallzero = 0;

    /* Set 0 to 1 :
       for(j = 0; j <= RNG_Table[RNG_kind].n_seed - 1; j++)
       if(!RNG_Table[RNG_kind].i_seed[j]) RNG_Table[RNG_kind].i_seed[j]++; */

    switch(RNG_kind) {
    case WICHMANN_HILL:
	I1 = I1 % 30269; I2 = I2 % 30307; I3 = I3 % 30323;

	/* map values equal to 0 mod modulus to 1. */
	if(I1 == 0) I1 = 1;
	if(I2 == 0) I2 = 1;
	if(I3 == 0) I3 = 1;
	return;

    case SUPER_DUPER:
	if(I1 == 0) I1 = 1;
	/* I2 = Congruential: must be ODD */
	I2 |= 1;
	break;

    case MARSAGLIA_MULTICARRY:
	if(I1 == 0) I1 = 1;
	if(I2 == 0) I2 = 1;
	break;

    case MERSENNE_TWISTER:
	if(initial) I1 = 624;
	 /* No action unless user has corrupted .Random.seed */
	if(I1 <= 0) I1 = 624;
	/* check for all zeroes */
	for (j = 1; j <= 624; j++)
	    if(STREAM_STATE(RNG_kind)[j] != 0) {
		notallzero = 1;
		break;
	    }
	if(!notallzero) Randomize(RNG_kind);
	break;

    case KNUTH_TAOCP:
    case KNUTH_TAOCP2:
	if(KT_pos <= 0) KT_pos = 100;
	/* check for all zeroes */
	for (j = 0; j < 100; j++)
	    if(RNG_Table[RNG_kind].i_seed[j] != 0) {
		notallzero = 1;
		break;
	    }
	if(!notallzero) Randomize(RNG_kind);
	break;
    case USER_UNIF:
	break;
    case LECUYER_CMRG:
	/* first set: not all zero, in [0, m1)
	   second set: not all zero, in [0, m2) */
    {
	unsigned int tmp;
	int allOK = 1;
	for (j = 0; j < 3; j++) {
	    tmp = RNG_Table[RNG_kind].i_seed[j];
	    if(tmp != 0) notallzero = 1;
	    if (tmp >= m1) allOK = 0;
	}
	if(!notallzero || !allOK) Randomize(RNG_kind);
	for (j = 3; j < 6; j++) {
	    tmp = RNG_Table[RNG_kind].i_seed[j];
	    if(tmp != 0) notallzero = 1;
	    if (tmp >= m2) allOK = 0;
	}
	if(!notallzero || !allOK) Randomize(RNG_kind);
    }
    break;
    default:
	error(_("FixupSeeds: unimplemented RNG kind %d"), RNG_kind);
    }
}

static void RNG_Init(RNGtype kind, Int32 seed)
{
    int j;

    *R_thread_normal_keep() = 0.0; /* zap Box-Muller history */

    /* Initial scrambling */
    for(j = 0; j < 50; j++)
	seed = (69069 * seed + 1);
    switch(kind) {
    case WICHMANN_HILL:
    case MARSAGLIA_MULTICARRY:
    case SUPER_DUPER:
    case MERSENNE_TWISTER:
	/* i_seed[0] is mti, *but* this is needed for historical consistency */
	for(j = 0; j < RNG_Table[kind].n_seed; j++) {
	    seed = (69069 * seed + 1);
	    STREAM_STATE(kind)[j] = seed;
	}
	FixupSeeds(kind, 1);
	break;
    case KNUTH_TAOCP:
	RNG_Init_R_KT(seed);
	break;
    case KNUTH_TAOCP2:
	RNG_Init_KT2(seed);
	break;
    case LECUYER_CMRG:
	for(j = 0; j < RNG_Table[kind].n_seed; j++) {
	    seed = (69069 * seed + 1);
	    while(seed >= m2) seed = (69069 * seed + 1);
	    STREAM_STATE(kind)[j] = seed;
	}
	break;
    case USER_UNIF:
	{
	R_thread_native_scope scope;
	R_thread_enter_native(&scope);
	User_unif_fun = R_FindSymbol("user_unif_rand", "", NULL);
	if (!User_unif_fun) error(_("'user_unif_rand' not in load table"));
	User_unif_init = (UnifInitFun) R_FindSymbol("user_unif_init", "", NULL);
	if (User_unif_init) (void) User_unif_init(seed);
	User_unif_nseed = R_FindSymbol("user_unif_nseed", "", NULL);
	User_unif_seedloc = R_FindSymbol("user_unif_seedloc", "",  NULL);
	if (User_unif_seedloc) {
	    int ns = 0;
	    if (!User_unif_nseed) {
		warning(_("cannot read seeds unless 'user_unif_nseed' is supplied"));
		R_thread_leave_native(&scope);
		break;
	    }
	    ns = *((int *) User_unif_nseed());
	    if (ns < 0 || ns > 625) {
		warning(_("seed length must be in 0...625; ignored"));
		R_thread_leave_native(&scope);
		break;
	    }
	    RNG_Table[kind].n_seed = ns;
	    RNG_Table[kind].i_seed = (Int32 *) User_unif_seedloc();
	}
	R_thread_leave_native(&scope);
	}
	break;
    default:
	error(_("RNG_Init: unimplemented RNG kind %d"), kind);
    }
}

static SEXP GetSeedsFromVar(void)
{
    SEXP seeds = R_findVarInFrame(R_GlobalEnv, R_SeedsSymbol);
    if (TYPEOF(seeds) == PROMSXP)
	seeds = eval(R_SeedsSymbol, R_GlobalEnv);
    return seeds;
}

static void Randomize(RNGtype kind)
{
/* Only called by  GetRNGstate() when there is no .Random.seed */
    RNG_Init(kind, TimeToSeed());
}

static bool GetRNGkind(SEXP seeds)
{
    /* Load RNG_kind, N01_kind Sample_kind from .Random.seed if present */
    int tmp;
    RNGtype newRNG; N01type newN01; Sampletype newSample;

    if (seeds == R_UnboundValue) return TRUE;
    if (!isInteger(seeds)) {
	if (seeds == R_MissingArg) /* How can this happen? */
	    R_MissingArgError_c(".Random.seed", R_CurrentExpression, "getRNGError");
	warning(_("'.Random.seed' is not an integer vector but of type '%s', so ignored"),
		R_typeToChar(seeds));
	goto invalid;
    }
    tmp = INTEGER_ELT(seeds, 0);
    /* avoid overflow here: max current value is 10705 */
    if (tmp == NA_INTEGER || tmp < 0 || tmp > 11000) {
	warning(_("'.Random.seed[1]' is not a valid integer, so ignored"));
	goto invalid;
    }
    newRNG = (RNGtype) (tmp % 100);
    newN01 = (N01type) (tmp % 10000 / 100);
    newSample = (Sampletype) (tmp / 10000);
    if (newN01 > KINDERMAN_RAMAGE || newSample > REJECTION) {
	warning(_("'.Random.seed[1]' is not a valid Normal type, so ignored"));
	goto invalid;
    }
    switch(newRNG) {
    case WICHMANN_HILL:
    case MARSAGLIA_MULTICARRY:
    case SUPER_DUPER:
    case MERSENNE_TWISTER:
    case KNUTH_TAOCP:
    case KNUTH_TAOCP2:
    case LECUYER_CMRG:
	break;
    case USER_UNIF:
	if(!User_unif_fun) {
	    warning(_("'.Random.seed[1] = 5' but no user-supplied generator, so ignored"));
	    goto invalid;
	}
	break;
    default:
	warning(_("'.Random.seed[1]' is not a valid RNG kind so ignored"));
	goto invalid;
    }
    RNG_kind = newRNG; N01_kind = newN01; Sample_kind = newSample;
    return false;
invalid:
    RNG_kind = RNG_DEFAULT; N01_kind = N01_DEFAULT; Sample_kind = Sample_DEFAULT;

    Randomize(RNG_kind);
    PutRNGstate(); // write out to .Random.seed
    return true;
}

static void GetRNGkindFromVar(void)
{
    SEXP seeds = PROTECT(GetSeedsFromVar());
    GetRNGkind(seeds);
    UNPROTECT(1);
}

static void copy_seeds_in(Int32 *i_seed, SEXP seeds, int len_seed)
{
    const int *p = INTEGER_RO(seeds); // will warn if R INTEGER type changes
    memcpy(i_seed, p + 1, sizeof(Int32) * len_seed);
}

void GetRNGstate(void)
{
#ifdef R_LIVE_RUNTIME
    if (RNG_JOB) {
        if (STREAM_SEEDED) return;
        RLiveStreams *s = R_live_streams;
        if (!s->seed.word[0])
            error("call set.seed() in this background job before drawing random numbers");
        struct RLiveRNG *rng = start_stream(LECUYER_CMRG);
        rng->reset_kind = s->seed.kind;
        memcpy(rng->state, s->seed.word, sizeof(s->seed.word));
        R_xlen_t n = s->index;
        for (int bit = 0; n; n >>= 1, bit++)
            if (n & 1) cmrg_jump(&jumps[bit], rng->state);
        return;
    }
#endif
    /* An ALTREP method can remove .Random.seed while we read it. */
    SEXP seeds = PROTECT(GetSeedsFromVar());
    if (seeds == R_UnboundValue)
	Randomize(RNG_kind);
    else if (!GetRNGkind(seeds)) {
	int len_seed = RNG_Table[RNG_kind].n_seed;
	/* Not sure whether this test is needed: wrong for USER_UNIF */
	int n = LENGTH(seeds);
	if(n > 1 && n < len_seed + 1)
	    error(_("'.Random.seed' has wrong length"));
	if(n == 1 && RNG_kind != USER_UNIF)
	    Randomize(RNG_kind);
	else {
	    copy_seeds_in(RNG_Table[RNG_kind].i_seed, seeds, len_seed);
	    FixupSeeds(RNG_kind, 0);
	}
    }
    UNPROTECT(1);
}

static R_INLINE void copy_seeds_out(SEXP seeds, Int32 *i_seed, int len_seed)
{
    int *p = INTEGER(seeds) + 1; // will warn if R INTEGER type changes
    memcpy(p, i_seed, sizeof(Int32) * len_seed);
}

void PutRNGstate(void)
{
    if (RNG_JOB) return;
    if (RNG_kind > LECUYER_CMRG || N01_kind > KINDERMAN_RAMAGE ||
	Sample_kind > REJECTION) {
	warning("Internal .Random.seed is corrupt: not saving");
	return;
    }

    /* Copy out seeds to  .Random.seed  */
    int len_seed = RNG_Table[RNG_kind].n_seed;
    int kinds = RNG_kind + 100 * N01_kind + 10000 * Sample_kind;

    SEXP seeds = R_findVarInFrame(R_GlobalEnv, R_SeedsSymbol);
    /* ALTREP length and data methods can lend the old seed to a
       callback after the sharing check. Only reuse plain vectors. */
    if (
#ifdef R_LIVE_RUNTIME
        /* A concurrent lookup can borrow a seed between NOT_SHARED
           and the last store. Publish a new vector in that case. */
        !R_live_jobs &&
#endif
        TYPEOF(seeds) == INTSXP && !ALTREP(seeds) && NOT_SHARED(seeds) &&
	ATTRIB(seeds) == R_NilValue && XLENGTH(seeds) == len_seed + 1) {
	INTEGER(seeds)[0] = kinds;
	copy_seeds_out(seeds, RNG_Table[RNG_kind].i_seed, len_seed);
    }
    else {
	/* need to allocate a fresh .Random.seed vector */
	seeds = PROTECT(allocVector(INTSXP, len_seed + 1));
	INTEGER(seeds)[0] = kinds;
	copy_seeds_out(seeds, RNG_Table[RNG_kind].i_seed, len_seed);

	/* assign only in the workspace */
	defineVar(R_SeedsSymbol, seeds, R_GlobalEnv);
	INCREMENT_NAMED(seeds);
	UNPROTECT(1);
    }
}

static void RNGkind(RNGtype newkind)
{
/* Choose a new kind of RNG.
 * Initialize its seed by calling the old RNG's unif_rand()
 */
    if (newkind == (RNGtype)-1) newkind = RNG_DEFAULT;
    if (RNG_JOB && newkind != MERSENNE_TWISTER && newkind != LECUYER_CMRG)
        error("use set.seed() or RNGkind() with Mersenne-Twister or L'Ecuyer-CMRG in a background job");
    switch(newkind) {
    case MARSAGLIA_MULTICARRY:
	warning(_("RNGkind: Marsaglia-Multicarry has poor statistical properties"));
    case WICHMANN_HILL:
    case SUPER_DUPER:
    case MERSENNE_TWISTER:
    case KNUTH_TAOCP:
    case USER_UNIF:
    case KNUTH_TAOCP2:
    case LECUYER_CMRG:
	break;
    default:
	error(_("RNGkind: unimplemented RNG kind %d"), newkind);
    }
    GetRNGstate();
    // precaution against corruption as per package randtoolbox
    double u = unif_rand();
    if (u < 0.0 || u > 1.0) {
	warning("someone corrupted the random-number generator: re-initializing");
	RNG_Init(newkind, TimeToSeed());
    } else
	RNG_Init(newkind, (Int32) (u * UINT_MAX));
#ifdef R_LIVE_RUNTIME
    if (RNG_JOB) {
        R_live_streams->rng->kind = R_live_streams->rng->reset_kind = newkind;
        return;
    }
#endif
    RNG_kind = newkind;
    PutRNGstate();
}

static N01type checked_normal_kind(N01type kind)
{
    /* N01type is an enumeration type, so this will probably get
       mapped to an unsigned integer type. */
    if (kind == KINDERMAN_RAMAGE && STREAM_KIND == MARSAGLIA_MULTICARRY) {
	warning(_("RNGkind: severe deviations from normality for Kinderman-Ramage + Marsaglia-Multicarry"));
    }
    if (kind == AHRENS_DIETER && STREAM_KIND == MARSAGLIA_MULTICARRY) {
	warning(_("RNGkind: deviations from normality for Ahrens-Dieter + Marsaglia-Multicarry"));
    }
    if (kind == (N01type)-1) kind = N01_DEFAULT;
    if (kind > KINDERMAN_RAMAGE)
	error(_("invalid Normal type in 'RNGkind'"));
    if (kind == USER_NORM) {
        if (RNG_JOB) error("a background job cannot use a user-supplied normal generator");
	User_norm_fun = R_FindSymbol("user_norm_rand", "", NULL);
	if (!User_norm_fun) error(_("'user_norm_rand' not in load table"));
    }
    return kind;
}

static void Norm_kind(N01type kind)
{
    kind = checked_normal_kind(kind);
    GetRNGstate(); /* might not be initialized */
    if (kind == BOX_MULLER)
	*R_thread_normal_keep() = 0.0; /* zap Box-Muller history */
#ifdef R_LIVE_RUNTIME
    if (RNG_JOB) {
        R_live_streams->rng->normal = kind;
        return;
    }
#endif
    N01_kind = kind;
    PutRNGstate();
}

static Sampletype checked_sample_kind(Sampletype kind)
{
    /* Sampletype is an enumeration type, so this will probably get
       mapped to an unsigned integer type. */
    if (kind == (Sampletype)-1) kind = Sample_DEFAULT;
    if (kind > REJECTION)
        error(_("invalid sample type in 'RNGkind'"));
    return kind;
}

static void Samp_kind(Sampletype kind)
{
    kind = checked_sample_kind(kind);
    GetRNGstate(); /* might not be initialized */
#ifdef R_LIVE_RUNTIME
    if (RNG_JOB) {
        R_live_streams->rng->sample = kind;
        return;
    }
#endif
    Sample_kind = kind;
    PutRNGstate();
}


/*------ .Internal interface ------------------------*/

attribute_hidden SEXP do_RNGkind (SEXP call, SEXP op, SEXP args, SEXP env)
{
    SEXP ans, rng, norm, sample;

    checkArity(op,args);
    if (!RNG_JOB) GetRNGstate();
    PROTECT(ans = allocVector(INTSXP, 3));
    INTEGER(ans)[0] = STREAM_KIND;
    INTEGER(ans)[1] = R_thread_normal_kind();
    INTEGER(ans)[2] = R_sample_kind();
    rng = CAR(args);
    norm = CADR(args);
    sample = CADDR(args);
    if (!RNG_JOB) GetRNGkindFromVar();
    if(!isNull(rng)) { /* set a new RNG kind */
	RNGkind((RNGtype) asInteger(rng));
    }
    if(!isNull(norm)) { /* set a new normal kind */
	Norm_kind((N01type) asInteger(norm));
    }
    if(!isNull(sample)) { /* set a new sample kind */
	Samp_kind((Sampletype) asInteger(sample));
    }
    UNPROTECT(1);
    return ans;
}


attribute_hidden SEXP do_setseed (SEXP call, SEXP op, SEXP args, SEXP env)
{
    SEXP skind, nkind, sampkind;
    int seed;

    checkArity(op, args);
#ifdef R_LIVE_RUNTIME
    if (RNG_JOB && isNull(CAR(args)))
	error("set.seed() requires an explicit seed in a background job");
#endif
    if(!isNull(CAR(args))) {
	seed = asInteger(CAR(args));
	if (seed == NA_INTEGER)
	    error(_("supplied seed is not a valid integer"));
    } else seed = TimeToSeed();
    skind = CADR(args);
    nkind = CADDR(args);
    sampkind = CADDDR(args);
#ifdef R_LIVE_RUNTIME
    if (RNG_JOB) {
	/* An explicit seed reproduces the submitting generator, even if
	   earlier draws came from the position's automatic CMRG stream.
	   A kind chosen explicitly persists within the invocation. */
	int kind = STREAM_SEEDED ? (int)R_live_streams->rng->reset_kind :
	    R_live_streams->seed.kind;
	if (!isNull(skind)) kind = asInteger(skind);
	if (kind == -1) kind = RNG_DEFAULT;
	if (kind != MERSENNE_TWISTER && kind != LECUYER_CMRG)
	    error("background set.seed() supports Mersenne-Twister and L'Ecuyer-CMRG");
	N01type normal = isNull(nkind) ? R_thread_normal_kind() :
	    checked_normal_kind((N01type) asInteger(nkind));
	Sampletype sample = isNull(sampkind) ? R_sample_kind() :
	    checked_sample_kind((Sampletype) asInteger(sampkind));
	struct RLiveRNG *rng = start_stream((RNGtype)kind);
	rng->normal = normal;
	rng->sample = sample;
	RNG_Init((RNGtype)kind, (Int32)seed);
	return R_NilValue;
    }
#endif
    GetRNGkindFromVar();
    if (!isNull(skind)) RNGkind((RNGtype) asInteger(skind));
    if (!isNull(nkind)) Norm_kind((N01type) asInteger(nkind));
    if(!isNull(sampkind)) Samp_kind((Sampletype) asInteger(sampkind));
    RNG_Init(RNG_kind, (Int32) seed); /* zaps BM history */
    PutRNGstate();
    return R_NilValue;
}


#ifdef R_LIVE_RUNTIME
/* Reserve once at submission. Even with a CMRG parent, use six fresh
   outputs as the root: jumping from nearby parent states would give
   successive submissions overlapping sequences. */
attribute_hidden RLiveSeed R_live_reserve_rng(void)
{
    RLiveSeed seed = { .kind = RNG_DEFAULT };
    SEXP opt = GetOption1(install("threads.rng"));
    if (!isNull(opt)) {
        const char *policy = isString(opt) && XLENGTH(opt) == 1 ?
            CHAR(STRING_ELT(opt, 0)) : "";
        if (!strcmp(policy, "explicit")) return seed;
        if (strcmp(policy, "auto"))
            error("options(threads.rng=) must be 'auto' or 'explicit'");
    }
    GetRNGstate();
    if (STREAM_KIND != MERSENNE_TWISTER && STREAM_KIND != LECUYER_CMRG)
        error("use Mersenne-Twister, L'Ecuyer-CMRG or options(threads.rng='explicit')");
    /* Only the session creates reservations, even at width one. */
    static bool ready = false;
    if (!ready) {
        init_jumps();
        ready = true;
    }
    seed.kind = STREAM_KIND;
    for (int i = 0; i < 6; i++)
        seed.word[i] = 1 + (unsigned int)(unif_rand() * (cmrg_modulus[i / 3] - 1));
    PutRNGstate();
    return seed;
}
#endif

/* S COMPATIBILITY */

/* The following entry points provide compatibility with S. */
/* These entry points should not be used by new R code. */
/* These entry points are now hidden */

attribute_hidden
void seed_in(long *ignored)
{
    GetRNGstate();
}

attribute_hidden
void seed_out(long *ignored)
{
    PutRNGstate();
}

/* ===================  Mersenne Twister ========================== */
/* From http://www.math.keio.ac.jp/~matumoto/emt.html */
/* New URL (accessed 2018-11-08):
   http://www.math.sci.hiroshima-u.ac.jp/~m-mat/eindex.html

   The initialization method in the 1998 code and paper had a minor
   issue that was addressed with new initialization approaches in an
   update in 2002.  R has always used a different initialization
   approach and is not affected by that issue.
*/

/* A C-program for MT19937: Real number version([0,1)-interval)
   (1999/10/28)
     genrand() generates one pseudorandom real number (double)
   which is uniformly distributed on [0,1)-interval, for each
   call. sgenrand(seed) sets initial values to the working area
   of 624 words. Before genrand(), sgenrand(seed) must be
   called once. (seed is any 32-bit integer.)
   Integer generator is obtained by modifying two lines.
     Coded by Takuji Nishimura, considering the suggestions by
   Topher Cooper and Marc Rieffel in July-Aug. 1997.

   Copyright (C) 1997, 1999 Makoto Matsumoto and Takuji Nishimura.
   When you use this, send an email to: matumoto@math.keio.ac.jp
   with an appropriate reference to your work.

   REFERENCE
   M. Matsumoto and T. Nishimura,
   "Mersenne Twister: A 623-Dimensionally Equidistributed Uniform
   Pseudo-Random Number Generator",
   ACM Transactions on Modeling and Computer Simulation,
   Vol. 8, No. 1, January 1998, pp 3--30.
*/

/* Period parameters */
#define N 624
#define M 397
#define MATRIX_A 0x9908b0df   /* constant vector a */
#define UPPER_MASK 0x80000000 /* most significant w-r bits */
#define LOWER_MASK 0x7fffffff /* least significant r bits */

/* Tempering parameters */
#define TEMPERING_MASK_B 0x9d2c5680
#define TEMPERING_MASK_C 0xefc60000
#define TEMPERING_SHIFT_U(y)  (y >> 11)
#define TEMPERING_SHIFT_S(y)  (y << 7)
#define TEMPERING_SHIFT_T(y)  (y << 15)
#define TEMPERING_SHIFT_L(y)  (y >> 18)

/* Initializing the array with a seed */
static void
MT_sgenrand(Int32 *mt, Int32 seed)
{
    int i;

    for (i = 0; i < N; i++) {
	mt[i] = seed & 0xffff0000;
	seed = 69069 * seed + 1;
	mt[i] |= (seed & 0xffff0000) >> 16;
	seed = 69069 * seed + 1;
    }
}

/* Initialization by "sgenrand()" is an example. Theoretically,
   there are 2^19937-1 possible states as an initial state.
   Essential bits in "seed_array[]" is following 19937 bits:
    (seed_array[0]&UPPER_MASK), seed_array[1], ..., seed_array[N-1].
   (seed_array[0]&LOWER_MASK) is discarded.
   Theoretically,
    (seed_array[0]&UPPER_MASK), seed_array[1], ..., seed_array[N-1]
   can take any values except all zeros.                             */

static double MT_genrand(Int32 *state)
{
    Int32 y;
    static const Int32 mag01[2]={0x0, MATRIX_A};
    /* mag01[x] = x * MATRIX_A  for x=0,1 */

    Int32 *mt = state + 1;
    int mti = state[0];

    if (mti >= N) { /* generate N words at one time */
	int kk;

	if (mti == N+1)   /* if sgenrand() has not been called, */
	    MT_sgenrand(mt, 4357); /* a default initial seed is used   */

	for (kk = 0; kk < N - M; kk++) {
	    y = (mt[kk] & UPPER_MASK) | (mt[kk+1] & LOWER_MASK);
	    mt[kk] = mt[kk+M] ^ (y >> 1) ^ mag01[y & 0x1];
	}
	for (; kk < N - 1; kk++) {
	    y = (mt[kk] & UPPER_MASK) | (mt[kk+1] & LOWER_MASK);
	    mt[kk] = mt[kk+(M-N)] ^ (y >> 1) ^ mag01[y & 0x1];
	}
	y = (mt[N-1] & UPPER_MASK) | (mt[0] & LOWER_MASK);
	mt[N-1] = mt[M-1] ^ (y >> 1) ^ mag01[y & 0x1];

	mti = 0;
    }

    y = mt[mti++];
    y ^= TEMPERING_SHIFT_U(y);
    y ^= TEMPERING_SHIFT_S(y) & TEMPERING_MASK_B;
    y ^= TEMPERING_SHIFT_T(y) & TEMPERING_MASK_C;
    y ^= TEMPERING_SHIFT_L(y);
    state[0] = mti;

    return ( (double)y * 2.3283064365386963e-10 ); /* reals: [0,1)-interval */
}

/*
   The following code was taken from earlier versions of
   http://www-cs-faculty.stanford.edu/~knuth/programs/rng.c-old
   http://www-cs-faculty.stanford.edu/~knuth/programs/rng.c
*/


/* This define may give a warning with clang, but is needed to comply
   with the prohibition on changing the code. */
#ifdef __clang__
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wkeyword-macro"
#endif
#define long Int32
#ifdef __clang__
#pragma clang diagnostic pop
#endif

#define ran_arr_buf       R_KT_ran_arr_buf
#define ran_arr_cycle     R_KT_ran_arr_cycle
#define ran_arr_ptr       R_KT_ran_arr_ptr
#define ran_arr_sentinel  R_KT_ran_arr_sentinel
#define ran_x             dummy

#define KK 100                     /* the long lag */
#define LL  37                     /* the short lag */
#define MM (1L<<30)                 /* the modulus */
#define TT  70   /* guaranteed separation between streams */
#define mod_diff(x,y) (((x)-(y))&(MM-1)) /* subtraction mod MM */
#define is_odd(x)  ((x)&1)          /* units bit of x */
static void ran_array(long aa[],int n)    /* put n new random numbers in aa */
{
  register int i,j;
  for (j=0;j<KK;j++) aa[j]=ran_x[j];
  for (;j<n;j++) aa[j]=mod_diff(aa[j-KK],aa[j-LL]);
  for (i=0;i<LL;i++,j++) ran_x[i]=mod_diff(aa[j-KK],aa[j-LL]);
  for (;i<KK;i++,j++) ran_x[i]=mod_diff(aa[j-KK],ran_x[i-LL]);
}
#define QUALITY 1009 /* recommended quality level for high-res use */
static long ran_arr_buf[QUALITY];
static long ran_arr_sentinel=(long)-1;
static long *ran_arr_ptr=&ran_arr_sentinel; /* the next random number, or -1 */

static long ran_arr_cycle(void)
{
  ran_array(ran_arr_buf,QUALITY);
  ran_arr_buf[KK]=(long)(-1);
  ran_arr_ptr=ran_arr_buf+1;
  return ran_arr_buf[0];
}

/* ===================  Knuth TAOCP  2002 ========================== */

/*    This program by D E Knuth is in the public domain and freely copyable.
 *    It is explained in Seminumerical Algorithms, 3rd edition, Section 3.6
 *    (or in the errata to the 2nd edition --- see
 *        http://www-cs-faculty.stanford.edu/~knuth/taocp.html
 *    in the changes to Volume 2 on pages 171 and following).              */

/*    N.B. The MODIFICATIONS introduced in the 9th printing (2002) are
      included here; there's no backwards compatibility with the original. */


static void ran_start(long seed)
{
  register int t,j;
  long x[KK+KK-1];              /* the preparation buffer */
  register long ss=(seed+2)&(MM-2);
  for (j=0;j<KK;j++) {
    x[j]=ss;                      /* bootstrap the buffer */
    ss<<=1; if (ss>=MM) ss-=MM-2; /* cyclic shift 29 bits */
  }
  x[1]++;              /* make x[1] (and only x[1]) odd */
  for (ss=seed&(MM-1),t=TT-1; t; ) {
    for (j=KK-1;j>0;j--) x[j+j]=x[j], x[j+j-1]=0; /* "square" */
    for (j=KK+KK-2;j>=KK;j--)
      x[j-(KK-LL)]=mod_diff(x[j-(KK-LL)],x[j]),
      x[j-KK]=mod_diff(x[j-KK],x[j]);
    if (is_odd(ss)) {              /* "multiply by z" */
      for (j=KK;j>0;j--)  x[j]=x[j-1];
      x[0]=x[KK];            /* shift the buffer cyclically */
      x[LL]=mod_diff(x[LL],x[KK]);
    }
    if (ss) ss>>=1; else t--;
  }
  for (j=0;j<LL;j++) ran_x[j+KK-LL]=x[j];
  for (;j<KK;j++) ran_x[j-LL]=x[j];
  for (j=0;j<10;j++) ran_array(x,KK+KK-1); /* warm things up */
  ran_arr_ptr=&ran_arr_sentinel;
}
/* ===================== end of Knuth's code ====================== */

static void RNG_Init_KT2(Int32 seed)
{
    ran_start(seed % 1073741821);
    KT_pos = 100;
}

static Int32 KT_next(void)
{
    if(KT_pos >= 100) {
	ran_arr_cycle();
	KT_pos = 0;
    }
    return ran_x[(KT_pos)++];
}

static void RNG_Init_R_KT(Int32 seed)
{
    SEXP fun, sseed, call, ans;
    PROTECT(fun = findVar1(install(".TAOCP1997init"), R_BaseEnv, CLOSXP, FALSE));
    if(fun == R_UnboundValue)
	error("function '.TAOCP1997init' is missing");
    PROTECT(sseed = ScalarInteger((int)(seed % 1073741821)));
    PROTECT(call = lang2(fun, sseed));
    ans = eval(call, R_GlobalEnv);
    memcpy(dummy, INTEGER(ans), 100*sizeof(int));
    UNPROTECT(3);
    KT_pos = 100;
}

/* Our PRNGs have at most 32 bit of precision. All generators except
   Knuth-TAOCP, Knuth-TAOCP-2002, and possibly the user-supplied ones
   have 31 or 32 bits of precision; the others are assumed to
   have at least 25. */
static R_INLINE double ru(void)
{
    double U = 33554432.0;
    return (floor(U*unif_rand()) + unif_rand())/U;
}

static double R_unif_index_0(double dn)
{
    double cut = INT_MAX;

    switch(STREAM_KIND) {
    case KNUTH_TAOCP:
    case USER_UNIF:
    case KNUTH_TAOCP2:
	cut = 33554431.0; /* 2^25 - 1 */
 	break;
    default:
 	break;
    }

    double u = dn > cut ? ru() : unif_rand();
    return floor(dn * u);
}

//generate a random non-negative integer < 2 ^ bits in 16 bit chunks
static double rbits(int bits)
{
    uint_least64_t v = 0;
    for (int n = 0; n <= bits; n += 16) {
	int v1 = (int) floor(unif_rand() * 65536);
	v = 65536 * v + v1;
    }
    const uint_least64_t one64 = 1L;
    // mask out the bits in the result that are not needed
    return (double) (v & ((one64 << bits) - 1));
}

double R_unif_index(double dn)
{
    if (R_sample_kind() == ROUNDING)
	return R_unif_index_0(dn);

    // rejection sampling from integers below the next larger power of two
    if (dn <= 0)
	return 0.0;
    int bits = (int) ceil(log2(dn));
    double dv;
    do { dv = rbits(bits); } while (dn <= dv);
    return dv;
}

Sampletype R_sample_kind(void)
{
#ifdef R_LIVE_RUNTIME
    if (RNG_JOB) return STREAM_SEEDED ? R_live_streams->rng->sample : Sample_DEFAULT;
#endif
    return Sample_kind;
}
