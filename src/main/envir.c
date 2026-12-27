/*
 *  R : A Computer Language for Statistical Data Analysis
 *  Copyright (C) 1999--2026  The R Core Team.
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
 *
 *
 *
 *  Environments:
 *
 *  All the action of associating values with symbols happens
 *  in this code.  An environment is (essentially) a list of
 *  environment "frames" of the form
 *
 *	FRAME(envir) = environment frame
 *	ENCLOS(envir) = parent environment
 *	HASHTAB(envir) = (optional) hash table
 *
 *  Each frame is a (tagged) list with
 *
 *	TAG(item) = symbol
 *	CAR(item) = value bound to symbol in this frame
 *	CDR(item) = next value on the list
 *
 *  When the value of a symbol is required, the environment is
 *  traversed frame-by-frame until a value is found.
 *
 *  If a value is not found during the traversal, the symbol's
 *  "value" slot is inspected for a value.  This "top-level"
 *  environment is where system functions and variables reside.
 *
 *  Environments with the NO_SPECIAL_SYMBOLS flag set are known to not
 *  contain any special symbols, as indicated by the IS_SPECIAL_SYMBOL
 *  macro.  Lookup for such a symbol can then bypass this environment
 *  without searching it.
 */

/* R 1.8.0: namespaces are no longer experimental, so the following
 *  are no longer 'experimental options', but rather three sections
 *  describing the API:
 *
 * NAMESPACES:
 *     R_BaseNamespace holds an environment that has R_GlobalEnv as
 *     its parent.  This environment does not actually contain any
 *     bindings of its own.  Instead, it redirects all fetches and
 *     assignments to the SYMVALUE fields of the base (R_BaseEnv)
 *     environment.  If evaluation occurs in R_BaseNamespace, then
 *     base is searched before R_GlobalEnv.
 *
 * ENVIRONMENT_LOCKING: Locking an environment prevents new bindings
 *     from being created and existing bindings from being removed.
 *
 * FANCY_BINDINGS: We have binding locking and "active bindings".
 *     When a binding is locked, its value cannot be changed.  It may
 *     still be removed from the environment if the environment is not
 *     locked.
 *
 *     Active bindings contain a function in their value cell.
 *     Getting the value of an active binding calls this function with
 *     no arguments and returns the result.  Assigning to an active
 *     binding calls this function with one argument, the new value.
 *     Active bindings may be useful for mapping external variables,
 *     such as C variables or data base entries, to R variables.  They
 *     may also be useful for making some globals thread-safe.
 *
 *     Bindings are marked as locked or active using bits 14 and 15 in
 *     their gp fields.  Since the save/load code writes out this
 *     field it means the value will be preserved across save/load.
 *     But older versions of R will interpret the entire gp field as
 *     the MISSING field, which may cause confusion.  If we keep this
 *     code, then we will need to make sure that there are no
 *     locked/active bindings in workspaces written for older versions
 *     of R to read.
 *
 * LT */

#ifdef HAVE_CONFIG_H
# include <config.h>
#endif

#define R_USE_SIGNALS 1
#include <Defn.h>
#include <Internal.h>
#include <R_ext/ObjectTable.h>

/* User-defined databases dispatch arbitrary native callbacks even during
 * variable lookup. Use the same reader barrier and reentry scope as .Call. */
static Rboolean thread_udb_exists(Rdb_exists fun, const char * const name, Rboolean *cache, R_ObjectTable *table)
{
    R_thread_native_scope scope;
    R_thread_enter_native(&scope);
    Rboolean result = fun(name, cache, table);
    R_thread_leave_native(&scope);
    return result;
}

static SEXP thread_udb_get(Rdb_get fun, const char * const name, Rboolean *cache, R_ObjectTable *table)
{
    R_thread_native_scope scope;
    R_thread_enter_native(&scope);
    SEXP result = fun(name, cache, table);
    R_thread_leave_native(&scope);
    return result;
}

static int thread_udb_remove(Rdb_remove fun, const char * const name, R_ObjectTable *table)
{
    R_thread_native_scope scope;
    R_thread_enter_native(&scope);
    int result = fun(name, table);
    R_thread_leave_native(&scope);
    return result;
}

static SEXP thread_udb_assign(Rdb_assign fun, const char * const name, SEXP value, R_ObjectTable *table)
{
    R_thread_native_scope scope;
    R_thread_enter_native(&scope);
    SEXP result = fun(name, value, table);
    R_thread_leave_native(&scope);
    return result;
}

static SEXP thread_udb_objects(Rdb_objects fun, R_ObjectTable *table)
{
    R_thread_native_scope scope;
    R_thread_enter_native(&scope);
    SEXP result = fun(table);
    R_thread_leave_native(&scope);
    return result;
}

static Rboolean thread_udb_canCache(Rdb_canCache fun, const char * const name, R_ObjectTable *table)
{
    R_thread_native_scope scope;
    R_thread_enter_native(&scope);
    Rboolean result = fun(name, table);
    R_thread_leave_native(&scope);
    return result;
}

static void thread_udb_onDetach(Rdb_onDetach fun, R_ObjectTable *table)
{
    R_thread_native_scope scope;
    R_thread_enter_native(&scope);
    fun(table);
    R_thread_leave_native(&scope);
    return;
}

static void thread_udb_onAttach(Rdb_onAttach fun, R_ObjectTable *table)
{
    R_thread_native_scope scope;
    R_thread_enter_native(&scope);
    fun(table);
    R_thread_leave_native(&scope);
    return;
}


#ifndef R_LIVE_RUNTIME
#define FAST_BASE_CACHE_LOOKUP  /* Define to enable fast lookups of symbols */
				/*    in global cache from base environment */
#endif

#define IS_USER_DATABASE(rho)  (OBJECT((rho)) && inherits((rho), "UserDefinedDatabase"))

/* attach() stores a database's external pointer in the hash slot.
   An ordinary classed environment still has a vector or a null slot.
   Inspecting that slot avoids dispatch and attribute access on a reader. */
static R_INLINE bool database_frame(SEXP env)
{
    return TYPEOF(HASHTAB(env)) == EXTPTRSXP;
}

/* A location grants write access, even when the first change is just
   to a binding flag. Every such operation requires a private frame. */
#ifdef R_LIVE_RUNTIME
static R_INLINE void require_local_frame(SEXP env)
{
    if (R_borrowed(env)) R_live_fail("cannot modify a shared environment");
}
#else
# define require_local_frame(env) ((void)0)
#endif

/* various definitions of macros/functions in Defn.h */

#define FRAME_LOCK_MASK (1<<14)
#define FRAME_IS_LOCKED(e) (ENVFLAGS(e) & FRAME_LOCK_MASK)
#define LOCK_FRAME(e) SET_ENVFLAGS(e, ENVFLAGS(e) | FRAME_LOCK_MASK)
/*#define UNLOCK_FRAME(e) SET_ENVFLAGS(e, ENVFLAGS(e) & (~ FRAME_LOCK_MASK))*/

/* use the same bits (15 and 14) in symbols and bindings */
static SEXP getActiveValue(SEXP);
static R_INLINE SEXP BINDING_VALUE(SEXP b)
{
    if (BNDCELL_TAG(b)) {
	R_expand_binding_value(b);
	return CAR0(b);
    }
    if (IS_ACTIVE_BINDING(b)) return getActiveValue(CAR(b));
    else return CAR(b);
}

#define SYMBOL_BINDING_VALUE(s) ((IS_ACTIVE_BINDING(s) ? getActiveValue(SYMVALUE(s)) : SYMVALUE(s)))
#define SYMBOL_HAS_BINDING(s) (IS_ACTIVE_BINDING(s) || (SYMVALUE(s) != R_UnboundValue))

#define SET_BINDING_VALUE(b,val) do { \
  SEXP __b__ = (b); \
  SEXP __val__ = (val); \
  if (BINDING_IS_LOCKED(__b__)) \
    error(_("cannot change value of locked binding for '%s'"), \
	  CHAR(PRINTNAME(TAG(__b__)))); \
  if (IS_ACTIVE_BINDING(__b__)) { \
    PROTECT(__val__); \
    setActiveValue(CAR(__b__), __val__); \
    UNPROTECT(1); \
   } else \
    SET_BNDCELL(__b__, __val__); \
} while (0)

#define SET_SYMBOL_BINDING_VALUE(sym, val) do { \
  SEXP __sym__ = (sym); \
  SEXP __val__ = (val); \
  if (BINDING_IS_LOCKED(__sym__)) \
    error(_("cannot change value of locked binding for '%s'"), \
	  CHAR(PRINTNAME(__sym__))); \
  if (IS_ACTIVE_BINDING(__sym__)) { \
    PROTECT(__val__); \
    setActiveValue(SYMVALUE(__sym__), __val__); \
    UNPROTECT(1); \
  } else \
    SET_SYMVALUE(__sym__, __val__); \
} while (0)

static void setActiveValue(SEXP fun, SEXP val)
{
    SEXP qfun = lang3(R_DoubleColonSymbol, R_BaseSymbol, R_QuoteSymbol);
    SEXP arg = lang2(qfun, val);
    SEXP expr = lang2(fun, arg);
    PROTECT(expr);
    eval(expr, R_BaseEnv);
    UNPROTECT(1);
}

static SEXP getActiveValue(SEXP fun)
{
    SEXP expr = LCONS(fun, R_NilValue);
    PROTECT(expr);
    expr = eval(expr, R_GlobalEnv);
    UNPROTECT(1);
    /* mark unmutable to prevent mutations in complex assignments */
    MARK_NOT_MUTABLE(expr);
    return expr;
}

/* Macro version of isNull for only the test against R_NilValue */
#define ISNULL(x) ((x) == R_NilValue)

/* Function to determine whethr an environment contains special symbols */
attribute_hidden Rboolean R_envHasNoSpecialSymbols (SEXP env)
{
    SEXP frame;

    /* A private worker cannot classify symbol flags. Leave the hint
       unset so a later caller searches any frame the worker returns. */
    if (R_private_heap() || HASHTAB(env) != R_NilValue)
	return FALSE;

    for (frame = FRAME(env); frame != R_NilValue; frame = CDR(frame))
	if (IS_SPECIAL_SYMBOL(TAG(frame)))
	    return FALSE;

    return TRUE;
}

/*----------------------------------------------------------------------

  Hash Tables

  We use a basic separate chaining algorithm.	A hash table consists
  of SEXP (vector) which contains a number of SEXPs (lists).

  The only non-static function is R_NewHashedEnv, which allows code to
  request a hashed environment.  All others are static to allow
  internal changes of implementation without affecting client code.
*/

#define HASHSIZE(x)	     ((int) STDVEC_LENGTH(x))
#define HASHPRI(x)	     ((int) STDVEC_TRUELENGTH(x))
#define HASHTABLEGROWTHRATE  1.2
#define HASHMINSIZE	     29
#define SET_HASHPRI(x,v)     SET_TRUELENGTH(x,v)
#define HASHCHAIN(table, i)  ((SEXP *) STDVEC_DATAPTR(table))[i]

#define IS_HASHED(x)	     (HASHTAB(x) != R_NilValue)

/*----------------------------------------------------------------------

  String Hashing

  This is taken from the second edition of the "Dragon Book" by
  Aho, Ullman and Sethi.

*/

/* was extern: used in this file and names.c (for the symbol table).

   This hash function seems to work well enough for symbol tables,
   and hash tables get saved as part of environments so changing it
   is a major decision.
 */
attribute_hidden int R_Newhashpjw(const char *s)
{
    char *p;
    unsigned h = 0, g;
    for (p = (char *) s; *p; p++) {
	h = (h << 4) + (*p);
	if ((g = h & 0xf0000000) != 0) {
	    h = h ^ (g >> 24);
	    h = h ^ g;
	}
    }
    return h;
}

/*----------------------------------------------------------------------

  R_HashSet

  Hashtable set function.  Sets 'symbol' in 'table' to be 'value'.
  'hashcode' must be provided by user.	Allocates some memory for list
  entries.

*/

static void R_HashSet(int hashcode, SEXP symbol, SEXP table, SEXP value,
		      Rboolean frame_locked)
{
    SEXP chain;

    /* Grab the chain from the hashtable */
    chain = VECTOR_ELT(table, hashcode);

    /* Search for the value in the chain */
    for (; !ISNULL(chain); chain = CDR(chain))
	if (TAG(chain) == symbol) {
	    SET_BINDING_VALUE(chain, value);
	    SET_MISSING(chain, 0);	/* Over-ride for new value */
	    return;
	}
    if (frame_locked)
	error(_("cannot add bindings to a locked environment"));
    if (ISNULL(chain))
	SET_HASHPRI(table, HASHPRI(table) + 1);
    /* Add the value into the chain */
    SEXP cell = CONS(value, VECTOR_ELT(table, hashcode));
    SET_TAG(cell, symbol);
    R_TABLE_UPDATE(SET_VECTOR_ELT(table, hashcode, cell));
    return;
}



/*----------------------------------------------------------------------

  R_HashGetLoc

  Return the binding cell, or R_NilValue if the name is absent.

*/

static R_INLINE SEXP R_HashGetLoc(int hashcode, SEXP symbol, SEXP table)
{
    SEXP chain = HASHCHAIN(table, hashcode);
    for (; !ISNULL(chain); chain = CDR(chain))
	if (TAG(chain) == symbol) return chain;
    return R_NilValue;
}

/* Search an ordinary frame after excluding base and user databases.
   Finding the cell does not run an active binding or force a promise. */
static R_INLINE SEXP frame_binding(SEXP env, SEXP symbol)
{
    SEXP table = HASHTAB(env);
    if (table != R_NilValue) {
	int hash = R_symbolHash(PRINTNAME(symbol)) % HASHSIZE(table);
	return R_HashGetLoc(hash, symbol, table);
    }
    SEXP cell = FRAME(env);
    while (cell != R_NilValue && TAG(cell) != symbol)
	cell = CDR(cell);
    return cell;
}



/*----------------------------------------------------------------------

  R_NewHashTable

  Hash table initialisation function.  Creates a table of size 'size'
  that increases in size by 'growth_rate' after a threshold is met.

*/

static SEXP R_NewHashTable(int size)
{
    SEXP table;

    if (size <= 0) size = HASHMINSIZE;

    /* Allocate hash table in the form of a vector */
    PROTECT(table = allocVector(VECSXP, size));
    SET_HASHPRI(table, 0);
    UNPROTECT(1);
    return(table);
}

/*----------------------------------------------------------------------

  R_NewHashedEnv

  Returns a new environment with a hash table initialized with default
  size.  The only non-static hash table function.
*/

SEXP R_NewHashedEnv(SEXP enclos, int size)
{
    SEXP s;

    PROTECT(enclos);
    PROTECT(s = NewEnvironment(R_NilValue, R_NilValue, enclos));
    SET_HASHTAB(s, R_NewHashTable(size));
    UNPROTECT(2);
    return s;
}


/*----------------------------------------------------------------------

  R_HashDelete

  Hash table delete function. Symbols are completely removed from the table;
  there is no way to mark a symbol as not present without actually removing
  it.
*/

static SEXP RemoveFromList(SEXP thing, SEXP list, int *found);

static void R_HashDelete(int hashcode, SEXP symbol, SEXP env, int *found)
{
    int idx;
    SEXP list, hashtab;

    hashtab = HASHTAB(env);
    idx = hashcode % HASHSIZE(hashtab);
    list = RemoveFromList(symbol, VECTOR_ELT(hashtab, idx), found);
    if (*found) {
	if (env == R_GlobalEnv)
	    R_DirtyImage = 1;
	if (list == R_NilValue)
	    SET_HASHPRI(hashtab, HASHPRI(hashtab) - 1);
	SET_VECTOR_ELT(hashtab, idx, list);
    }
}




/*----------------------------------------------------------------------

  R_HashResize

  Hash table resizing function Increase the size of the hash table by
  the growth_rate of the table.	 The vector is reallocated, however
  the lists with in the hash table have their pointers shuffled around
  so that they are not reallocated.

*/

static SEXP R_HashResize(SEXP table)
{
    /* Do some checking */
    if (TYPEOF(table) != VECSXP)
	error("first argument ('table') not of type VECSXP, from R_HashResize");

    /* This may have to change.	 The growth rate should
       be independent of the size (not implemented yet) */
    /* hash_grow = HASHSIZE(table); */

    /* Allocate the new hash table */
    SEXP new_table = R_NewHashTable(1 + (int)(HASHSIZE(table) * HASHTABLEGROWTHRATE));
    for (int counter = 0; counter < length(table); counter++) {
	SEXP chain = VECTOR_ELT(table, counter);
	while (!ISNULL(chain)) {
	    int new_hashcode = R_Newhashpjw(CHAR(PRINTNAME(TAG(chain)))) %
		HASHSIZE(new_table);
	    SEXP new_chain = VECTOR_ELT(new_table, new_hashcode);
	    /* If using a primary slot then increase HASHPRI */
	    if (ISNULL(new_chain))
		SET_HASHPRI(new_table, HASHPRI(new_table) + 1);
	    SEXP tmp_chain = chain;
	    chain = CDR(chain);
	    SETCDR(tmp_chain, new_chain);
	    SET_VECTOR_ELT(new_table, new_hashcode,  tmp_chain);
#ifdef MIKE_DEBUG
	    fprintf(stdout, "HASHSIZE = %d\nHASHPRI = %d\ncounter = %d\nHASHCODE = %d\n",
		    HASHSIZE(table), HASHPRI(table), counter, new_hashcode);
#endif
	}
    }
    /* Some debugging statements */
#ifdef MIKE_DEBUG
    fprintf(stdout, "Resized O.K.\n");
    fprintf(stdout, "Old size: %d, New size: %d\n",
	    HASHSIZE(table), HASHSIZE(new_table));
    fprintf(stdout, "Old pri: %d, New pri: %d\n",
	    HASHPRI(table), HASHPRI(new_table));
#endif
    return new_table;
} /* end R_HashResize */



/*----------------------------------------------------------------------

  R_HashSizeCheck

  Hash table size rechecking function.	Compares the load factor
  (size/# of primary slots used)  to a particular threshold value.
  Returns true if the table needs to be resized.

*/

static int R_HashSizeCheck(SEXP table)
{
    int resize;
    double thresh_val;

    /* Do some checking */
    if (TYPEOF(table) != VECSXP)
	error("first argument ('table') not of type VECSXP, R_HashSizeCheck");
    resize = 0; thresh_val = 0.85;
    if ((double)HASHPRI(table) > (double)HASHSIZE(table) * thresh_val)
	resize = 1;
    return resize;
}



/*----------------------------------------------------------------------

  R_HashFrame

  Hashing for environment frames.  This function ensures that the
  first frame in the given environment has been hashed.	 Ultimately
  all enironments should be created in hashed form.  At that point
  this function will be redundant.

*/

static SEXP R_HashFrame(SEXP rho)
{
    int hashcode;
    SEXP frame, chain, tmp_chain, table;

    /* Do some checking */
    if (TYPEOF(rho) != ENVSXP)
	error("first argument ('table') not of type ENVSXP, from R_HashVector2Hash");
    table = HASHTAB(rho);
    frame = FRAME(rho);
    while (!ISNULL(frame)) {
	hashcode = R_symbolHash(PRINTNAME(TAG(frame))) % HASHSIZE(table);
	chain = VECTOR_ELT(table, hashcode);
	/* If using a primary slot then increase HASHPRI */
	if (ISNULL(chain)) SET_HASHPRI(table, HASHPRI(table) + 1);
	tmp_chain = frame;
	frame = CDR(frame);
	SETCDR(tmp_chain, chain);
	SET_VECTOR_ELT(table, hashcode, tmp_chain);
    }
    SET_FRAME(rho, R_NilValue);
    return rho;
}


/* ---------------------------------------------------------------------

   R_HashProfile

   Profiling tool for analyzing hash table performance.  Returns a
   three element list with components:

   size: the total size of the hash table

   nchains: the number of non-null chains in the table (as reported by
	    HASHPRI())

   counts: an integer vector the same length as size giving the length of
	   each chain (or zero if no chain is present).  This allows
	   for assessing collisions in the hash table.
 */

static SEXP R_HashProfile(SEXP table)
{
    SEXP chain, ans, chain_counts, nms;
    int i, count;

    PROTECT(ans = allocVector(VECSXP, 3));
    PROTECT(nms = allocVector(STRSXP, 3));
    SET_STRING_ELT(nms, 0, mkChar("size"));    /* size of hashtable */
    SET_STRING_ELT(nms, 1, mkChar("nchains")); /* number of non-null chains */
    SET_STRING_ELT(nms, 2, mkChar("counts"));  /* length of each chain */
    setAttrib(ans, R_NamesSymbol, nms);
    UNPROTECT(1);

    SET_VECTOR_ELT(ans, 0, ScalarInteger(length(table)));
    SET_VECTOR_ELT(ans, 1, ScalarInteger(HASHPRI(table)));

    PROTECT(chain_counts = allocVector(INTSXP, length(table)));
    for (i = 0; i < length(table); i++) {
	chain = VECTOR_ELT(table, i);
	count = 0;
	for (; chain != R_NilValue ; chain = CDR(chain)) {
	    count++;
	}
	INTEGER(chain_counts)[i] = count;
    }

    SET_VECTOR_ELT(ans, 2, chain_counts);

    UNPROTECT(2);
    return ans;
}



/*----------------------------------------------------------------------

  Environments

  The following code implements variable searching for environments.

*/


/*----------------------------------------------------------------------

  InitGlobalEnv

  Create the initial global environment.  The global environment is
  no longer a linked list of environment frames.  Instead it is a
  vector of environments which is searched from beginning to end.

  Note that only the first frame of each of these environments is
  searched.  This is intended to make it possible to implement
  namespaces at some (indeterminate) point in the future.

  We hash the initial environment.  100 is a magic number discovered
  by Ross.  Change it if you feel inclined.

*/

#define USE_GLOBAL_CACHE
#ifdef USE_GLOBAL_CACHE  /* NB leave in place: see below */
/* R_GlobalCache stores the first binding found from R_GlobalEnv.
   The location is the binding LISTSXP cell, or the symbol itself
   for a binding in the base package. The threaded build uses atomic
   slots cleared to NULL. The serial build uses a hash table with
   R_UnboundValue for a flushed entry.

   The cache for a variable is flushed if a new binding for it is
   created in a global frame or if the variable is removed from any
   global frame.

   In the serial build, symbols in the global cache with values from
   the base environment are flagged with BASE_SYM_CACHED, so their
   values can be returned without looking in the hash table.
   They must still have entries in the hash table, however, so that
   they can be flushed as needed.

   To make sure the cache is valid, all binding creations and removals
   from global frames must go through the interface functions in this
   file.

   Initially only the R_GlobalEnv frame is a global frame.  Additional
   global frames can only be created by attach.  All other frames are
   considered local.  Whether a frame is local or not is recorded in
   the highest order bit of the ENVFLAGS field (the gp field of
   sxpinfo).

   It is possible that the benefit of caching may be significantly
   reduced if we introduce namespace management.  Since maintaining
   cache integrity is a bit tricky and since it might complicate
   threading a bit (I'm not sure it will but it needs to be thought
   through if nothing else) it might make sense to remove caching at
   that time.  To make that easier, the ifdef's should probably be
   left in place.

   L. T. */

#define GLOBAL_FRAME_MASK (1<<15)
#define IS_GLOBAL_FRAME(e) (ENVFLAGS(e) & GLOBAL_FRAME_MASK)
#define MARK_AS_GLOBAL_FRAME(e) \
  SET_ENVFLAGS(e, ENVFLAGS(e) | GLOBAL_FRAME_MASK)
#define MARK_AS_LOCAL_FRAME(e) \
  SET_ENVFLAGS(e, ENVFLAGS(e) & (~ GLOBAL_FRAME_MASK))

#ifdef R_LIVE_RUNTIME
attribute_hidden _Atomic(SEXP) R_GlobalCache[R_GLOBAL_CACHE_SIZE];
#else
#define INITIAL_CACHE_SIZE 1000
static SEXP R_GlobalCache, R_GlobalCachePreserve;
#endif
#endif
attribute_hidden
struct RNamespaceSymbols {
    SEXP base_name, exports, lazydata, get_name, load, x;
} R_namespace_symbols;

attribute_hidden void InitBaseEnv(void)
{
    R_EmptyEnv = NewEnvironment(R_NilValue, R_NilValue, R_NilValue);
    R_BaseEnv = NewEnvironment(R_NilValue, R_NilValue, R_EmptyEnv);
}

attribute_hidden void InitGlobalEnv(void)
{
    R_GlobalEnv = R_NewHashedEnv(R_BaseEnv, 0);
    R_MethodsNamespace = R_GlobalEnv; // so it is initialized.
#ifdef NEW_CODE /* Not used */
    HASHTAB(R_GlobalEnv) = R_NewHashTable(100);
#endif
#ifdef USE_GLOBAL_CACHE
    MARK_AS_GLOBAL_FRAME(R_GlobalEnv);
#ifndef R_LIVE_RUNTIME
    R_GlobalCache = R_NewHashTable(INITIAL_CACHE_SIZE);
    R_GlobalCachePreserve = CONS(R_GlobalCache, R_NilValue);
    R_PreserveObject(R_GlobalCachePreserve);
#endif
#endif
    R_BaseNamespace = NewEnvironment(R_NilValue, R_NilValue, R_GlobalEnv);
    R_PreserveObject(R_BaseNamespace);
    SET_SYMVALUE(install(".BaseNamespaceEnv"), R_BaseNamespace);
    R_namespace_symbols.base_name = ScalarString(mkChar("base"));
    R_PreserveObject(R_namespace_symbols.base_name);
    R_namespace_symbols.exports = install("exports");
    R_namespace_symbols.lazydata = install("lazydata");
    R_namespace_symbols.get_name = install("getNamespaceName");
    R_namespace_symbols.load = install("loadNamespace");
    R_namespace_symbols.x = install("x");
    R_NamespaceRegistry = R_NewHashedEnv(R_NilValue, 0);
    R_PreserveObject(R_NamespaceRegistry);
    defineVar(R_BaseSymbol, R_BaseNamespace, R_NamespaceRegistry);
    /**** needed to properly initialize the base namespace */
}

#ifdef USE_GLOBAL_CACHE
#ifdef R_LIVE_RUNTIME
/* The location identifies its own key. It is either the symbol itself
   (base) or a binding cell tagged with the symbol. A collision evicts
   one entry. Readers can fill a slot concurrently without allocating,
   resizing a table or touching a symbol header. The session changes
   frames only after readers finish, so the pointer is the only field
   that needs atomic access. */
static R_INLINE void R_AddGlobalCache(SEXP symbol, SEXP place)
{
    atomic_store_explicit(R_global_cache_slot(symbol), place, memory_order_relaxed);
}

static void R_FlushGlobalCache(SEXP symbol)
{
    R_AddGlobalCache(symbol, NULL);
}
#else
static int hashIndex(SEXP symbol, SEXP table)
{
    SEXP c = PRINTNAME(symbol);
    return R_symbolHash(c) % HASHSIZE(table);
}

static void R_FlushGlobalCache(SEXP sym)
{
    SEXP entry = R_HashGetLoc(hashIndex(sym, R_GlobalCache), sym,
			      R_GlobalCache);
    if (entry != R_NilValue) {
	SETCAR(entry, R_UnboundValue);
#ifdef FAST_BASE_CACHE_LOOKUP
	UNSET_BASE_SYM_CACHED(sym);
#endif
    }
}

#endif

static void R_FlushGlobalCacheFromTable(SEXP table)
{
    int i, size;
    SEXP chain;
    size = HASHSIZE(table);
    for (i = 0; i < size; i++) {
	for (chain = VECTOR_ELT(table, i); chain != R_NilValue; chain = CDR(chain))
	    R_FlushGlobalCache(TAG(chain));
    }
}

/**
 Flush the cache based on the names provided by the user defined
 table, specifically returned from calling objects() for that
 table.
 */
static void R_FlushGlobalCacheFromUserTable(SEXP udb)
{
    int n, i;
    R_ObjectTable *tb;
    SEXP names;
    tb = (R_ObjectTable*) R_ExternalPtrAddr(udb);
    names = thread_udb_objects(tb->objects, tb);
    n = length(names);
    for(i = 0; i < n ; i++)
	R_FlushGlobalCache(Rf_installTrChar(STRING_ELT(names,i)));
}

#ifndef R_LIVE_RUNTIME
static void R_AddGlobalCache(SEXP symbol, SEXP place)
{
    int oldpri = HASHPRI(R_GlobalCache);
    R_HashSet(hashIndex(symbol, R_GlobalCache), symbol, R_GlobalCache, place,
	      FALSE);
#ifdef FAST_BASE_CACHE_LOOKUP
    if (symbol == place)
	SET_BASE_SYM_CACHED(symbol);
    else
	UNSET_BASE_SYM_CACHED(symbol);
#endif
    if (oldpri != HASHPRI(R_GlobalCache) &&
	HASHPRI(R_GlobalCache) > 0.85 * HASHSIZE(R_GlobalCache)) {
	R_GlobalCache = R_HashResize(R_GlobalCache);
	SETCAR(R_GlobalCachePreserve, R_GlobalCache);
    }
}

static SEXP R_GetGlobalCacheLoc(SEXP symbol)
{
#ifdef FAST_BASE_CACHE_LOOKUP
    if (BASE_SYM_CACHED(symbol))
	return symbol;
#endif

    SEXP entry = R_HashGetLoc(hashIndex(symbol, R_GlobalCache), symbol, R_GlobalCache);
    return entry == R_NilValue ? R_UnboundValue : BINDING_VALUE(entry);
}
#endif

static SEXP searchGlobalVarLoc(SEXP symbol, bool shared);

/* Both interpreters cache only the first binding visible from
   .GlobalEnv. A call can continue past a non-function. */
static R_INLINE SEXP findGlobalVarLoc(SEXP symbol, bool shared)
{
    SEXP loc = R_GetGlobalCacheLoc(symbol);
    return loc == R_UnboundValue ? searchGlobalVarLoc(symbol, shared) : loc;
}
#endif /* USE_GLOBAL_CACHE */


/*----------------------------------------------------------------------
  R_GetBindingType
*/

/* Unwrap nested promises to the innermost one.
   Uses Floyd's cycle detection to guard against promise loops. */
static SEXP promiseUnwrap(SEXP x)
{
    SEXP slow = x;
    Rboolean advance_slow = FALSE;
    while (TRUE) {
	SEXP code = PRCODE(x);
	if (TYPEOF(code) != PROMSXP) return x;

	x = code;
	if (x == slow)
	    error(_("cycle detected in promise chain"));

	if (advance_slow)
	    slow = PRCODE(slow);
	advance_slow = !advance_slow;
    }
}

/* Inspect the location itself. No getter or expansion of an immediate
   scalar is needed. Only the final promise can be changing independently
   of the frame's writer protocol. */
static R_BindingType_t binding_type(SEXP cell, SEXP *promise)
{
    if (!cell || cell == R_UnboundValue || cell == R_NilValue)
        return R_BindingTypeUnbound;
    bool base = TYPEOF(cell) == SYMSXP;
    if (!base && BNDCELL_TAG(cell))
        return R_BindingTypeValue;
    if (IS_ACTIVE_BINDING(cell))
        return R_BindingTypeActive;
    SEXP value = base ? SYMVALUE(cell) : CAR(cell);
    if (value == R_UnboundValue)
        return R_BindingTypeUnbound;
    if (value == R_MissingArg)
        return R_BindingTypeMissing;
    if (TYPEOF(value) != PROMSXP)
        return R_BindingTypeValue;
    *promise = promiseUnwrap(value);
    return R_BindingTypeDelayed;
}

static void check_binding(SEXP env, SEXP sym)
{
    if (TYPEOF(sym) != SYMSXP)
        error(_("not a symbol"));
    if (TYPEOF(env) != ENVSXP)
        error(_("not an environment"));
}

static SEXP lookup_frame_location(SEXP, SEXP, Rboolean *);
static int ddVal(SEXP);

typedef enum { BIND_TYPE, BIND_EXPR, BIND_ENV, BIND_FUN } BindingField;

/* Forcing clears the promise's environment. Inspect both fields inside
   the same read, whether the promise came from a named binding or dots. */
static SEXP promise_field(SEXP p, BindingField field,
                          R_BindingType_t *type)
{
#ifdef R_LIVE_RUNTIME
    if (R_borrowed(p) && !R_live_watch_promise(R_live->job, p)) return NULL;
#endif
    *type = PROMISE_IS_EVALUATED(p) ? R_BindingTypeForced : R_BindingTypeDelayed;
    SEXP value = field == BIND_ENV ? PRENV(p) :
        field == BIND_EXPR ? R_PromiseExpr(p) : R_NilValue;
#ifdef R_LIVE_RUNTIME
    if (R_borrowed(p)) R_live_leave_promise(R_live->job);
#endif
    return value;
}

static SEXP promise_info(SEXP p, BindingField field, R_BindingType_t *type)
{
#ifdef R_LIVE_RUNTIME
    if (R_borrowed(p)) {
        R_live->job->length = field;
        SEXP value = R_live_lookup(p, R_NilValue, LIVE_PROMISE_INFO);
        *type = R_live->job->binding_type;
        return value;
    }
#endif
    return promise_field(p, field, type);
}

/* Keep the location inside the read. Return only the requested object,
   never a mutable cell. */
static SEXP binding_field(SEXP env, SEXP sym, BindingField field,
                          R_BindingType_t *type)
{
    SEXP cell = lookup_frame_location(env, sym, NULL), p = NULL;
    *type = binding_type(cell, &p);
    if (field == BIND_FUN && *type == R_BindingTypeActive)
        return TYPEOF(cell) == SYMSXP ? SYMVALUE(cell) : CAR(cell);
    if (!p) return R_NilValue;
#ifdef R_LIVE_RUNTIME
    /* A private frame can forward a promise from a shared frame. */
    if (!R_borrowed(env)) return promise_info(p, field, type);
#endif
    return promise_field(p, field, type);
}

static SEXP binding_info(SEXP sym, SEXP env, BindingField field,
                         R_BindingType_t *type)
{
    check_binding(env, sym);
#ifdef R_LIVE_RUNTIME
    if (R_borrowed(env)) {
        R_live->job->length = field;
        SEXP value = R_live_lookup(env, sym, LIVE_BINDING_INFO);
        *type = R_live->job->binding_type;
        return value;
    }
#endif
    return binding_field(env, sym, field, type);
}

R_BindingType_t R_GetBindingType(SEXP sym, SEXP env)
{
    R_BindingType_t type;
    binding_info(sym, env, BIND_TYPE, &type);
    return type;
}

#ifdef R_LIVE_RUNTIME
static Rboolean mget_needs_eval(SEXP value)
{
    return isFunction(value) || TYPEOF(value) == PROMSXP;
}
#endif

static SEXP internChar(const char *, int, cetype_t, bool);

#ifdef R_LIVE_RUNTIME
static SEXP live_binding_info(RLiveJob *job)
{
    return binding_field(job->env, job->symbol, job->length, &job->binding_type);
}

static SEXP live_binding(RLiveJob *job, SEXP env, SEXP symbol)
{
    if (IS_USER_DATABASE(env))
        job->failure = "cannot access user database binding";
    else {
        R_BindingType_t kind = R_GetBindingType(symbol, env);
        if (kind == R_BindingTypeActive)
            job->failure = "cannot read active binding";
        else if (kind != R_BindingTypeUnbound)
            return R_findVarInFrame(env, symbol);
    }
    return R_UnboundValue;
}

/* A package managing the actual seed binding also expects RNG calls to
   use it. No lookup is redirected, and a lexical shadow is unrelated. */
static R_INLINE void note_seed(SEXP env, SEXP symbol)
{
    if (symbol == R_SeedsSymbol && env == R_GlobalEnv && R_live_streams)
        R_live_streams->session_rng = true;
}

/* A package may swap in a private seed and restore the old one on
   exit. Acquire ownership at the store, before any other task can
   observe the intermediate binding or advance the wrong generator. */
static R_INLINE void write_seed(SEXP env, SEXP symbol, SEXP value)
{
    if (symbol == R_SeedsSymbol && env == R_GlobalEnv && R_live_streams) {
        R_live_streams->session_rng = true;
        if (R_live_heap) {
            PROTECT(value);
            R_live_exclusive();
            UNPROTECT(1);
        }
    }
}

/* NULL means the session must handle the operation. A missing name
   is an ordinary read and returns R_UnboundValue. */
static R_INLINE SEXP read_binding(SEXP env, SEXP symbol, bool inherit)
{
    if (database_frame(env)) return NULL;
    note_seed(env, symbol);
    SEXP cell = env == R_GlobalEnv && inherit ? findGlobalVarLoc(symbol, true)
                                            : lookup_frame_location(env, symbol, NULL);
    if (!cell) return NULL;
    if (cell == symbol)
        return IS_ACTIVE_BINDING(symbol) ? NULL : SYMVALUE(symbol);
    if (cell == R_NilValue) return R_UnboundValue;
    if (IS_ACTIVE_BINDING(cell)) return NULL;
    if (BNDCELL_TAG(cell)) return R_live ? R_live_immediate(cell) : NULL;
    return CAR0(cell);
}

/* Follow one direct promise wrapper, local name or ..n. A worker
   holds a read slot and watches this promise. Inspect only the
   immediate frame, without invoking a getter or forcing a value. */
attribute_hidden SEXP R_live_argument_binding(SEXP promise)
{
    if (TYPEOF(PRCODE(promise)) == PROMSXP) return PRCODE(promise);
    SEXP name = PREXPR(promise);
    if (!isSymbol(name) || name == R_DotsSymbol || name == R_SeedsSymbol)
        return R_NilValue;
    SEXP env = PRENV(promise);
    if (env == R_NilValue || database_frame(env)) return R_NilValue;
    SEXP key = DDVAL(name) ? R_DotsSymbol : name;
    SEXP cell = lookup_frame_location(env, key, NULL);
    if (cell == R_NilValue || IS_ACTIVE_BINDING(cell)) return R_NilValue;
    SEXP value = cell == key ? SYMVALUE(key) :
        BNDCELL_TAG(cell) ? R_NilValue : CAR0(cell);
    if (key == name) return value;
    /* Leave missing positions and invalid indices to ddfindVar. */
    int i = ddVal(name);
    if (i <= 0 || TYPEOF(value) != DOTSXP) return R_NilValue;
    for (; i > 1 && value != R_NilValue; --i) value = CDR(value);
    return value == R_NilValue ? R_NilValue : CAR0(value);
}

static SEXP method_argument(RLiveJob *job, SEXP frame, const char *key)
{
    if (job) {
        SEXP value = live_binding(job, frame, install(key));
        return job->failure ? NULL : value;
    }
    SEXP symbol = R_live_find_symbol(key);
    return symbol == R_NilValue ? NULL : read_binding(frame, symbol, false);
}

/* A delayed S3 registration forwards to get(method, envir = home).
   With a NULL job, follow that binding read-only on the worker. Never
   force the forwarding promise or save the target across lookups. */
static SEXP live_method(RLiveJob *job, SEXP frame)
{
    SEXP method = method_argument(job, frame, "method");
    if (!method || (!job && ALTREP(method))) return NULL;
    SEXP home = method_argument(job, frame, "home");
    if (!home) return NULL;
    if (!isEnvironment(home) || !isString(method) || XLENGTH(method) != 1) {
        if (!job) return NULL;
        job->failure = "invalid delayed S3 method";
        return R_UnboundValue;
    }
    SEXP key = STRING_ELT(method, 0);
    SEXP name = job ? installTrChar(key) : R_live_find_tr_symbol(key);
    if (name == R_NilValue) return NULL;
    for (SEXP env = home; env != R_EmptyEnv; env = ENCLOS(env)) {
        SEXP value = job ? live_binding(job, env, name) : read_binding(env, name, true);
        if (value != R_UnboundValue || (job && job->failure)) return value;
    }
    if (!job) return NULL;
    job->failure = "cannot find registered S3 method";
    return R_UnboundValue;
}

static SEXP live_value(RLiveJob *job, SEXP env, SEXP value)
{
    if (TYPEOF(value) == PROMSXP && LEVELS(value) == PROMISE_METHOD_MASK) {
        value = live_method(job, PRENV(value));
        if (job->failure) return R_UnboundValue;
    }
    if (TYPEOF(value) != PROMSXP) return value;
    if (PROMISE_IS_EVALUATED(value)) return PRVALUE(value);
    if (LEVELS(value) == PROMISE_LOADER_MASK) return eval(value, env);
    /* A user promise can run arbitrary code. Hand the promise to the
       requesting interpreter, which will acquire the session first. */
    job->mode = LIVE_FORCE;
    return value;
}

/* Keep one root for the list. The worker can retain a single element
   after dropping the list, so lend each value as for a single lookup. */
static SEXP live_frame_values(RLiveJob *job)
{
    SEXP env = job->env, names = job->symbol;
    SEXP defaults = R_NilValue, values = R_NilValue;
    int start = 0;
    if (job->mode == LIVE_MGET) {
        names = CAR(job->symbol);
        defaults = CADR(job->symbol);
        start = INTEGER_ELT(CADDR(job->symbol), 0);
        values = CADDDR(job->symbol);
    }
    int n = LENGTH(names);
    int count = LENGTH(defaults);
    /* This session list is private to the request. While the worker is
       parked, fill only the unread slots after the previous callback. */
    if (!start) values = allocVector(VECSXP, n);
    PROTECT(values);
    for (int i = start; i < n; i++) {
        SEXP key = installTrChar(STRING_ELT(names, i));
        SEXP value = live_binding(job, env, key);
        if (job->failure) break;
        if (value == R_UnboundValue) {
            if (!count) {
                job->failure = "shared binding removed during enumeration";
                break;
            }
            /* Only the worker can evaluate a missing-value callback.
               An ordinary default leaves later lookups independent. */
            SET_VECTOR_ELT(values, i, R_UnboundValue);
            if (mget_needs_eval(VECTOR_ELT(defaults, i % count))) break;
            continue;
        }
        value = live_value(job, env, value);
        if (job->failure || job->mode == LIVE_FORCE) break;
        MARK_NOT_MUTABLE(value);
        SET_VECTOR_ELT(values, i, value);
    }
    UNPROTECT(1);
    return values;
}

/* The live stack keeps a value reachable across collections. Saturate
   reference counts before the reader leaves the table, so a concurrent
   replacement cannot modify the borrowed object in place. */
static R_INLINE SEXP lend_value(RLiveJob *job, SEXP from, SEXP value)
{
    if (value != R_UnboundValue && R_LIVE_FOREIGN(value)) {
        MARK_NOT_MUTABLE(from);
        MARK_NOT_MUTABLE(value);
    }
    R_live_count_lookup(job);
    return value;
}

static SEXP read_promise(RLiveJob *job, SEXP p, bool method)
{
    if (!R_live_watch_promise(job, p)) return NULL;
    if (method && LEVELS(p) == PROMISE_METHOD_MASK) {
        SEXP frame = PRENV(p);
        R_live_leave_promise(job);
        SEXP value = live_method(NULL, frame);
        if (!value || TYPEOF(value) != PROMSXP) return value;
        return read_promise(job, value, false);
    }
    SEXP value = PROMISE_TAG(p) ? R_live_immediate(p) :
        PROMISE_IS_EVALUATED(p) ? PRVALUE(p) : NULL;
    R_live_leave_promise(job);
    return value;
}

/* Resolve an ordinary group under one read slot. If a name needs
   translation, lazy loading or a missing-value callback, leave the
   whole request to the usual resolver, preserving evaluation order. */
static int read_group(RLiveJob *job)
{
    SEXP env = job->env, names = job->symbol, defaults = R_NilValue;
    if (database_frame(env)) return 0;
    if (job->mode == LIVE_MGET) {
        if (INTEGER_ELT(CADDR(job->symbol), 0)) return 0;
        names = CAR(job->symbol);
        defaults = CADR(job->symbol);
    }
    int n = LENGTH(names), count = LENGTH(defaults);
    /* job->value protects the temporary result during scalar boxing. */
    SEXP values = job->value = allocVector(VECSXP, n);
    for (int i = 0; i < n; ++i) {
        SEXP key = R_live_find_tr_symbol(STRING_ELT(names, i));
        if (key == R_NilValue) return 0;
        SEXP value = read_binding(env, key, false);
        if (value && TYPEOF(value) == PROMSXP)
            value = read_promise(job, value, true);
        if (!value || (value == R_UnboundValue &&
                       (!count || mget_needs_eval(VECTOR_ELT(defaults, i % count)))))
            return 0;
        SET_VECTOR_ELT(values, i, value);
    }
    R_live_stage_group(job, values);
    job->value = lend_value(job, env, values);
    return job->value != NULL;
}

/* Never run user code here. NULL requests session handling. */
attribute_hidden SEXP R_live_search_binding(RLiveJob *job, SEXP from, SEXP symbol,
                                            RLiveLookup mode)
{
    for (SEXP env = from; env != R_EmptyEnv; env = ENCLOS(env)) {
        SEXP value = read_binding(env, symbol, mode != LIVE_FRAME);
        if (!value) return NULL;
        if (TYPEOF(value) == PROMSXP) {
            value = read_promise(job, value, true);
            if (!value) return NULL;
        }
        if (value != R_UnboundValue &&
            (mode != LIVE_FUNCTION || isFunction(value) || value == R_MissingArg))
            return lend_value(job, from, value);
        if (mode == LIVE_FRAME) break;
    }
    R_live_count_lookup(job);
    return R_UnboundValue;
}

static int frame_size(SEXP env, int all);
static void frame_names(SEXP, int, SEXP);

/* These queries inspect a location without invoking its binding. Even
   an unbound base symbol has a slot for the two binding flags. */
static SEXP binding_flag(SEXP env, SEXP symbol, RLiveLookup mode)
{
    int base = env == R_BaseEnv || env == R_BaseNamespace;
    SEXP cell = base ? symbol : frame_binding(env, symbol);
    if (mode == LIVE_EXISTS)
        return (base ? SYMBOL_HAS_BINDING(symbol) : cell != R_NilValue) ?
            R_TrueValue : R_FalseValue;
    if (cell == R_NilValue) return R_UnboundValue;
    return (mode == LIVE_BINDING_LOCKED ? BINDING_IS_LOCKED(cell) :
            IS_ACTIVE_BINDING(cell)) ? R_TrueValue : R_FalseValue;
}

attribute_hidden int R_live_try_read(RLiveJob *job)
{
    if (job->mode <= LIVE_FUNCTION) {
        job->value = R_live_read_binding(job, job->env, job->symbol, job->mode);
        return job->value != NULL;
    }
    if (job->mode == LIVE_INSTALL) {
        job->value = R_live_find_symbol(job->text);
        return job->value != R_NilValue;
    }
    if (job->mode == LIVE_STRING) {
        /* Unlike symbols, interned strings can be collected. */
        SEXP s = internChar(job->text, job->length, job->encoding, false);
        if (s == R_NilValue) return 0;
        MARK_NOT_MUTABLE(s);
        job->value = s;
        return 1;
    }
    SEXP env = job->env, value;
    switch (job->mode) {
    case LIVE_WAIT:
        /* Publication makes the value immutable. A session wait can
           still remove warnings from the other slot of this box. */
        job->value = VECTOR_ELT(env, 0);
        return 1;
    case LIVE_FRAME_VALUES: case LIVE_MGET:
        return read_group(job);
    case LIVE_STORAGE: {
        SEXP owner;
        value = R_thread_vector_data(env, &owner);
        /* A locked wrapper must remain the sole owner of its storage.
           Mark the owner before releasing the read slot. */
        lend_value(job, env, owner);
        job->value = value;
        return 1;
    }
    case LIVE_PROMISE:
        /* Once forced, including by the caller of a map, read directly. */
        value = read_promise(job, env, false);
        if (!value) return 0;
        break;
    case LIVE_PARENT:
        value = ENCLOS(env);
        break;
    case LIVE_OPTION:
        value = R_live_option(job->symbol);
        if (!value) return 0;
        break;
    case LIVE_S4:
        if (TYPEOF(env) == PROMSXP && !R_live_watch_promise(job, env)) return 0;
        value = (LEVELS(env) & S4_OBJECT_MASK) ? R_TrueValue : R_FalseValue;
        if (TYPEOF(env) == PROMSXP) R_live_leave_promise(job);
        break;
    case LIVE_ENV_LOCKED:
        value = FRAME_IS_LOCKED(env) ? R_TrueValue : R_FalseValue;
        break;
    case LIVE_BINDING_INFO:
        if (database_frame(env)) return 0;
        value = live_binding_info(job);
        if (!value) return 0;
        break;
    case LIVE_PROMISE_INFO:
        value = promise_field(env, job->length, &job->binding_type);
        if (!value) return 0;
        break;
    case LIVE_BINDING_ACTIVE: case LIVE_BINDING_LOCKED: case LIVE_EXISTS:
        if (database_frame(env)) return 0;
        value = binding_flag(env, job->symbol, job->mode);
        break;
    case LIVE_FRAME_SIZE: case LIVE_FRAME_NAMES: {
        if (database_frame(env)) {
            job->failure = "cannot enumerate a user database";
            return 1;
        }
        int all = job->mode == LIVE_FRAME_SIZE || job->symbol == R_TrueValue;
        job->length = frame_size(env, all);
        job->value = R_NilValue;
        if (job->mode == LIVE_FRAME_NAMES) {
            /* Only the worker allocates. The print names remain rooted
               by their symbols. No binding getter is invoked. */
            job->value = allocVector(STRSXP, job->length);
            frame_names(env, all, job->value);
        }
        R_live_count_lookup(job);
        return 1;
    }
    case LIVE_ATTRIBUTE_CELLS: {
        /* Keep a stable list for raw traversals, lending the values
           individually so a later replacement can drop the old cells. */
        SEXP a = (ATTRIB)(env);
        job->value = allocVector(LISTSXP, length(a));
        for (SEXP dst = job->value; a != R_NilValue; a = CDR(a), dst = CDR(dst)) {
            MARK_NOT_MUTABLE(CAR0(a));
            SET_TAG(dst, TAG(a));
            SETCAR(dst, CAR0(a));
        }
        R_live_count_lookup(job);
        return 1;
    }
    case LIVE_ATTRIBUTE:
        value = R_NilValue;
        for (SEXP a = (ATTRIB)(env); a != R_NilValue; a = CDR(a))
            if (TAG(a) == job->symbol) {
                /* getAttrib may expand compact row names or signal an
                   error for obsolete dimnames. Keep those on the session. */
                if (job->symbol == R_RowNamesSymbol ||
                    (job->symbol == R_DimNamesSymbol && TYPEOF(CAR0(a)) == LISTSXP))
                    return 0;
                value = CAR0(a);
                break;
            }
        break;
    default:
        return 0;
    }
    job->value = lend_value(job, env, value);
    return job->value != NULL;
}

static SEXP findRootPromise(SEXP);
static Rboolean missing_symbol(SEXP, SEXP, SEXP);
static SEXP argument_missing(SEXP, SEXP, SEXP);
static int RemoveVariable(SEXP, int, SEXP);

/* Resolve the target and assign on the session thread, without running
   a binding's getter, setter or any other user callback. */
static void live_assign(RLiveJob *job)
{
    SEXP env = job->env, symbol = job->symbol;
    int search_parents = job->mode == LIVE_SET;
    for (;;) {
        if (IS_USER_DATABASE(env)) {
            job->failure = "cannot assign to a user database binding";
            return;
        }
        SEXP cell = R_findVarLocInFrame(env, symbol).cell;
        if (search_parents && !cell) {
            env = ENCLOS(env);
            if (env == R_EmptyEnv) {
                env = R_GlobalEnv;
                search_parents = 0;
            }
            continue;
        }
        if (env == R_EmptyEnv)
            job->failure = "cannot assign in the empty environment";
        else if (job->mode == LIVE_REMOVE) {
            if (FRAME_IS_LOCKED(env) || env == R_BaseEnv || env == R_BaseNamespace)
                job->failure = "cannot remove a binding from a locked environment";
            else
                job->value = RemoveVariable(symbol, R_symbolHash(PRINTNAME(symbol)), env) ?
                    R_TrueValue : R_FalseValue;
        }
        else if (cell && IS_ACTIVE_BINDING(cell))
            job->failure = "cannot write active binding";
        else if (cell ? BINDING_IS_LOCKED(cell) : FRAME_IS_LOCKED(env))
            job->failure = "cannot change locked binding or environment";
        else if (job->mode == LIVE_SET && symbol == R_SeedsSymbol && env == R_GlobalEnv) {
            /* Only the requesting interpreter can switch its stream.
               Let it take exclusive access before changing the seed. */
            job->mode = LIVE_EXCLUSIVE;
        }
        else {
            if (!R_live_share(job)) return;
            PROTECT(job->value);
            defineVar(symbol, job->value, env);
            UNPROTECT(1);
        }
        return;
    }
}

static SEXP live_options(void *data)
{
    RLiveJob *job = data;
    SEXP result = do_options(R_NilValue, job->symbol, job->value, R_BaseEnv);
    job->visible = R_Visible;
    return result;
}

static SEXP callR1(SEXP, SEXP);

static SEXP live_namespace(void *data)
{
    RLiveJob *job = data;
    return callR1(R_namespace_symbols.load, job->symbol);
}

static SEXP live_call_error(SEXP condition, void *data)
{
    return condition;
}

attribute_hidden void R_live_resolve(void *data)
{
    RLiveJob *job = data;
    SEXP symbol = job->symbol, value = R_UnboundValue;
    if (job->mode == LIVE_GC) {
        job->value = do_gc(R_NilValue, symbol, job->env, R_BaseEnv);
        return;
    }
    if (job->mode == LIVE_PRESERVE || job->mode == LIVE_RELEASE) {
        /* A released object can still be on the caller's stack. */
        MARK_NOT_MUTABLE(job->env);
        if (job->mode == LIVE_PRESERVE) R_PreserveObject(job->env);
        else R_ReleaseObject(job->env);
        job->value = R_NilValue;
        return;
    }
    if (job->mode == LIVE_OPTIONS || job->mode == LIVE_NAMESPACE ||
        job->mode == LIVE_SUBMIT) {
        SEXP (*invoke)(void *) = live_namespace;
        if (job->mode != LIVE_NAMESPACE) {
            if (!R_live_share(job)) return;
            invoke = job->mode == LIVE_OPTIONS ? live_options : R_live_submit;
        }
        PROTECT(job->mode == LIVE_NAMESPACE ? R_NilValue : job->value);
        Rboolean visible = R_Visible;
        value = PROTECT(R_tryCatchError(invoke, job, live_call_error, NULL));
        R_Visible = visible;
        MARK_NOT_MUTABLE(value);
        job->value = value;
        UNPROTECT(2);
        return;
    }
    if (job->mode == LIVE_DEFINE || job->mode == LIVE_SET ||
        job->mode == LIVE_REMOVE) {
        live_assign(job);
        return;
    }
    if (job->mode == LIVE_PROMISE_BEGIN) {
        SEXP p = job->env;
        if (PROMISE_IS_EVALUATED(p)) {
            job->value = PRVALUE(p);
            return;
        }
        /* Only the session marks a shared promise in progress. A hard
           worker cancellation leaves its mark for publish_live to clear. */
        job->length = PRSEEN(p);
        if (job->length != 1) {
            job->forcing = CONS(p, job->forcing);
            SET_PRSEEN(p, 1);
        }
        job->value = R_UnboundValue;
        return;
    }
    if (job->mode == LIVE_ARGUMENT_RESULT) {
        R_live_share(job);
        return;
    }
    if (job->mode == LIVE_PROMISE_RESULT) {
        if (job->value && R_live_share(job)) {
            SET_PRVALUE(job->env, job->value);
            SET_PRSEEN(job->env, 0);
            SET_PRENV(job->env, R_NilValue);
        } else SET_PRSEEN(job->env, 2);
        /* Publishing a frame can register several nested evaluations
           at once. Leave only active marks for cancellation to unwind. */
        SEXP prev = R_NilValue;
        for (SEXP p = job->forcing; p != R_NilValue; prev = p, p = CDR(p)) {
            if (CAR(p) != job->env) continue;
            if (prev == R_NilValue) job->forcing = CDR(p);
            else SETCDR(prev, CDR(p));
            break;
        }
        return;
    }
    if (job->mode == LIVE_LAPACK) {
        R_live_lapack(job);
        return;
    }
#ifdef USE_ICU
    if (job->mode == LIVE_COLLATION) {
        R_init_collation();
        job->value = R_TrueValue;
        return;
    }
#endif
    if (job->mode == LIVE_INSTALL) {
        job->value = install(job->text);
        return;
    }
    if (job->mode != LIVE_STRING) R_live_count_lookup(job);
    if (job->mode == LIVE_MISSING_ARGUMENT) {
        job->value = argument_missing(symbol, job->env, job->forcing);
        return;
    }
    if (job->mode == LIVE_MISSING) {
        int missing;
        if (TYPEOF(job->env) == PROMSXP) {
            SEXP p = findRootPromise(job->env);
            missing = !PROMISE_IS_EVALUATED(p) && isSymbol(PREXPR(p)) &&
                missing_symbol(PREXPR(p), PRENV(p), job->forcing);
            MARK_NOT_MUTABLE(job->env);
        }
        else missing = missing_symbol(symbol, job->env, job->forcing);
        job->value = missing ? R_TrueValue : R_FalseValue;
        return;
    }
    if (job->mode == LIVE_NAMED_CLOSURE)
        value = R_thread_named_closure(symbol, job->env);
    else if (job->mode == LIVE_OPTION) value = GetOption1(symbol);
    else if (job->mode == LIVE_CHECK_COLON) {
        const char *check = getenv("_R_CHECK_LENGTH_COLON_");
        value = check && StringTrue(check) ? R_TrueValue : R_FalseValue;
    }
    else if (job->mode == LIVE_COMPARE_LANGUAGE)
        value = ScalarInteger(R_language_comparison());
    else if (job->mode == LIVE_DEPARSE_OP) {
        /* Only the base primitive's precedence and the class of :: or
           ::: matter. Formatting a name must not force a lazy binding. */
        value = SYMVALUE(symbol);
        if (TYPEOF(value) != BUILTINSXP && TYPEOF(value) != SPECIALSXP &&
            TYPEOF(value) != CLOSXP)
            value = R_NilValue;
    }
    else if (job->mode == LIVE_SAME_POINTER) {
        MARK_NOT_MUTABLE(symbol);
        value = EXTPTR_PTR(job->env) == EXTPTR_PTR(symbol) ? R_TrueValue : R_FalseValue;
    }
    else if (job->mode == LIVE_ENV_LOCKED)
        value = R_EnvironmentIsLocked(job->env) ? R_TrueValue : R_FalseValue;
    else if (job->mode == LIVE_PROMISE_INFO)
        value = promise_field(job->env, job->length, &job->binding_type);
    else if (job->mode == LIVE_BINDING_INFO) {
        if (IS_USER_DATABASE(job->env)) {
            job->failure = "cannot access user database binding";
            return;
        }
        value = live_binding_info(job);
    }
    else if (job->mode == LIVE_EXISTS || job->mode == LIVE_BINDING_LOCKED ||
             job->mode == LIVE_BINDING_ACTIVE) {
        /* Metadata queries never invoke a binding. */
        if (IS_USER_DATABASE(job->env)) {
            job->failure = "cannot access user database binding";
            return;
        }
        value = binding_flag(job->env, symbol, job->mode);
    }
    else if (job->mode == LIVE_FRAME_VALUES || job->mode == LIVE_MGET) {
        value = live_frame_values(job);
        if (job->failure) return;
    }
    else if (job->mode == LIVE_S4)
        value = IS_S4_OBJECT(job->env) ? R_TrueValue : R_FalseValue;
    else if (job->mode == LIVE_PARENT) value = ENCLOS(job->env);
    else if (job->mode == LIVE_ATTRIBUTE) value = getAttrib(job->env, symbol);
    else if (job->mode == LIVE_PROMISE) {
        if (!PROMISE_IS_EVALUATED(job->env)) {
            job->mode = LIVE_FORCE;
            value = job->env;
        }
        else value = PRVALUE(job->env);
    }
    else if (job->mode == LIVE_STRING)
        value = mkCharLenCE(job->text, job->length, job->encoding);
    else for (SEXP env = job->env; env != R_EmptyEnv; env = ENCLOS(env)) {
        value = job->mode == LIVE_VALUE || job->mode == LIVE_FUNCTION
            ? read_binding(env, symbol, true) : NULL;
        if (!value) value = live_binding(job, env, symbol);
        if (job->failure) return;
        if (value != R_UnboundValue) {
            if (job->mode == LIVE_SUBSTITUTE) {
                /* Even a forced promise substitutes its original code. */
                while (TYPEOF(value) == PROMSXP) value = PREXPR(value);
                break;
            }
            if (job->mode == LIVE_DOTS) {
                if (value == R_MissingArg || TYPEOF(value) == DOTSXP) {
                    value = env;
                    break;
                }
                value = R_UnboundValue;
                continue;
            }
            value = live_value(job, env, value);
            if (job->failure) return;
            if (job->mode != LIVE_FUNCTION || isFunction(value) ||
                value == R_MissingArg) break;
            value = R_UnboundValue;
        }
        if (job->mode == LIVE_FRAME || job->mode == LIVE_SUBSTITUTE) break;
    }
    if (job->mode == LIVE_DOTS && value == R_UnboundValue) value = R_EmptyEnv;
    if (value != R_UnboundValue) {
        if (job->mode != LIVE_STRING) MARK_NOT_MUTABLE(job->env);
        MARK_NOT_MUTABLE(value);
    }
    job->value = value;
}
#endif

attribute_hidden SEXP do_bindingType(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP sym = CAR(args);
    SEXP env = CADR(args);
    switch(R_GetBindingType(sym, env)) {
    case R_BindingTypeUnbound: return mkString("unbound");
    case R_BindingTypeValue: return mkString("value");
    case R_BindingTypeMissing: return mkString("missing");
    case R_BindingTypeDelayed: return mkString("delayed");
    case R_BindingTypeForced: return mkString("forced");
    case R_BindingTypeActive: return mkString("active");
    default: error("unknown binding type; should not happen");
    }
}

attribute_hidden
SEXP do_delayedBindingExpr(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP sym = CAR(args);
    SEXP env = CADR(args);
    return R_DelayedBindingExpression(sym, env);
}

attribute_hidden
SEXP do_delayedBindingEnv(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP sym = CAR(args);
    SEXP env = CADR(args);
    return R_DelayedBindingEnvironment(sym, env);
}

attribute_hidden
SEXP do_forcedBindingExpr(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP sym = CAR(args);
    SEXP env = CADR(args);
    return R_ForcedBindingExpression(sym, env);
}


/*----------------------------------------------------------------------

  unbindVar

  Remove a value from an environment. This happens only in the frame
  of the specified environment.

  FIXME ? should this also unbind the symbol value slot when rho is
  R_BaseEnv.
  This is only called from eval.c in applydefine and bcEval
  (and applydefine only works for unhashed environments, so not base).
*/

static SEXP RemoveFromList(SEXP thing, SEXP list, int *found)
{
    if (list == R_NilValue) {
	*found = 0;
	return R_NilValue;
    }
    else if (TAG(list) == thing) {
	*found = 1;
	SET_BNDCELL(list, R_UnboundValue); /* in case binding is cached */
	LOCK_BINDING(list);                /* in case binding is cached */
	SEXP rest = CDR(list);
	SETCDR(list, R_NilValue);          /* to fix refcnt on 'rest' */
	return rest;
    }
    else {
	SEXP last = list;
	SEXP next = CDR(list);
	while (next != R_NilValue) {
	    if (TAG(next) == thing) {
		*found = 1;
		SETCAR(next, R_UnboundValue); /* in case binding is cached */
		LOCK_BINDING(next);           /* in case binding is cached */
		SETCDR(last, CDR(next));
		SETCDR(next, R_NilValue);     /* to fix refcnt on 'list' */
		return list;
	    }
	    else {
		last = next;
		next = CDR(next);
	    }
	}
	*found = 0;
	return list;
    }
}

attribute_hidden void unbindVar(SEXP symbol, SEXP rho)
{
    int hashcode;
    int found;
    SEXP c;

    if (rho == R_BaseNamespace)
	error(_("cannot unbind in the base namespace"));
    if (rho == R_BaseEnv)
	error(_("unbind in the base environment is unimplemented"));
    if (FRAME_IS_LOCKED(rho))
	error(_("cannot remove bindings from a locked environment"));
    bool outer = R_begin_table_update();
    if (HASHTAB(rho) == R_NilValue) {
	SEXP list;
	list = RemoveFromList(symbol, FRAME(rho), &found);
	if (found) {
	    if (rho == R_GlobalEnv) R_DirtyImage = 1;
	    SET_FRAME(rho, list);
#ifdef USE_GLOBAL_CACHE
	    if (IS_GLOBAL_FRAME(rho))
		R_FlushGlobalCache(symbol);
#endif
	}
    }
    else {
	/* This branch is used e.g. via sys.source, utils::data */
	c = PRINTNAME(symbol);
	hashcode = R_symbolHash(c) % HASHSIZE(HASHTAB(rho));
	R_HashDelete(hashcode, symbol, rho, &found);
#ifdef USE_GLOBAL_CACHE
	if (found && IS_GLOBAL_FRAME(rho))
	     R_FlushGlobalCache(symbol);
#endif
    }
    R_end_table_update(outer);
}



/*----------------------------------------------------------------------

  findVarLocInFrame

  Look up the location of the value of a symbol in a
  single environment frame.  Almost like R_findVarInFrame, but
  does not return the value. R_NilValue if not found.

  Callers set *canCache = TRUE or NULL
*/

static SEXP lookup_frame_location(SEXP rho, SEXP symbol, Rboolean *canCache)
{
    if (rho == R_BaseEnv || rho == R_BaseNamespace)
	return (SYMVALUE(symbol) == R_UnboundValue) ? R_NilValue : symbol;

    if (rho == R_EmptyEnv)
	return R_NilValue;

    if(database_frame(rho)) {
	R_ObjectTable *table;
	SEXP val, tmp = R_NilValue;
	table = (R_ObjectTable *) R_ExternalPtrAddr(HASHTAB(rho));
	/* Better to use exists() here if we don't actually need the value! */
	val = thread_udb_get(table->get, CHAR(PRINTNAME(symbol)), canCache, table);
	if(val != R_UnboundValue) {
	    /* The result should probably be identified as being from
	       a user database, or maybe use an active binding
	       mechanism to allow setting a new value to get back to
	       the data base. */
	    tmp = allocSExp(LISTSXP);
	    SETCAR(tmp, val);
	    SET_TAG(tmp, symbol);
	    /* If the database has a canCache method, then call that.
	       Otherwise, we believe the setting for canCache. */
	    if(canCache && table->canCache) {
		PROTECT(tmp);
		*canCache = thread_udb_canCache(table->canCache, CHAR(PRINTNAME(symbol)), table);
		UNPROTECT(1);
	    }
	    MARK_NOT_MUTABLE(val); /* to keep complex assignment code sane */
	}
	return(tmp);
    }

    return frame_binding(rho, symbol);
}

/* A reader can inspect a cell under the table read protocol. Returning
   it as a mutable location requires a frame owned by this interpreter. */
static SEXP findVarLocInFrame(SEXP rho, SEXP symbol, Rboolean *canCache)
{
    require_local_frame(rho);
    return lookup_frame_location(rho, symbol, canCache);
}


/*
  External version and accessor functions. Returned value is cast as
  an opaque pointer to insure it is only used by routines in this
  group.  This allows the implementation to be changed without needing
  to change other files.
*/

R_varloc_t R_findVarLocInFrame(SEXP rho, SEXP symbol)
{
    SEXP binding = findVarLocInFrame(rho, symbol, NULL);
    R_varloc_t val;
    val.cell = binding == R_NilValue ? NULL : binding;
    return val;
}

attribute_hidden
SEXP R_GetVarLocValue(R_varloc_t vl)
{
    SEXP cell = vl.cell;
    if (cell == NULL || cell == R_UnboundValue)
	return R_UnboundValue;
    else if (TYPEOF(cell) == SYMSXP)
	return SYMBOL_BINDING_VALUE(cell);
    else return BINDING_VALUE(cell);
}

attribute_hidden
SEXP R_GetVarLocSymbol(R_varloc_t vl)
{
    return TAG(vl.cell);
}

/* used in methods */
Rboolean R_GetVarLocMISSING(R_varloc_t vl)
{
    return MISSING(vl.cell);
}

attribute_hidden
void R_SetVarLocValue(R_varloc_t vl, SEXP value)
{
    SET_BINDING_VALUE(vl.cell, value);
}


/*----------------------------------------------------------------------

  R_findVarInFrame

  Look up the value of a symbol in a single environment frame.	This
  is the basic building block of all variable lookups.

  It is important that this be as efficient as possible.

  The final argument is usually TRUE and indicates whether the
  lookup is being done in order to get the value (TRUE) or
  simply to check whether there is a value bound to the specified
  symbol in this frame (FALSE).  This is used for get() and exists().
*/

/* The caller has already handled borrowed frames and any access to
   the session's seed binding. Keep the actual frame search shared. */
static R_INLINE SEXP frame_value(SEXP rho, SEXP symbol, Rboolean doGet)
{
    if (TYPEOF(rho) == NILSXP)
	error(_("use of NULL environment is defunct"));

    if (rho == R_BaseNamespace || rho == R_BaseEnv)
	return SYMBOL_BINDING_VALUE(symbol);

    if (rho == R_EmptyEnv)
	return R_UnboundValue;

    if(IS_USER_DATABASE(rho)) {
	/* Use the objects function pointer for this symbol. */
	R_ObjectTable *table;
	SEXP val = R_UnboundValue;
	table = (R_ObjectTable *) R_ExternalPtrAddr(HASHTAB(rho));
	if(table->active) {
	    if(doGet)
		val = thread_udb_get(table->get, CHAR(PRINTNAME(symbol)), NULL, table);
	    else {
		if(thread_udb_exists(table->exists, CHAR(PRINTNAME(symbol)), NULL, table))
		    val = thread_udb_get(table->get, CHAR(PRINTNAME(symbol)), NULL, table);
		else
		    val = R_UnboundValue;
	    }
	    MARK_NOT_MUTABLE(val); /* to keep complex assignment code sane */
	}
	return(val);
    }
    SEXP cell = frame_binding(rho, symbol);
    return cell == R_NilValue ? R_UnboundValue : BINDING_VALUE(cell);
}

// In Rinternals.h
SEXP findVarInFrame3(SEXP rho, SEXP symbol, Rboolean doGet)
{
#ifdef R_LIVE_RUNTIME
    if (doGet) note_seed(rho, symbol);
    if (R_borrowed(rho)) return R_live_lookup(rho, symbol, LIVE_FRAME);
#endif
    return frame_value(rho, symbol, doGet);
}

/* This variant of findVarinFrame3 is needed to avoid running active
   binding functions in calls to exists() with mode = "any" */
Rboolean R_existsVarInFrame(SEXP rho, SEXP symbol)
{
#ifdef R_LIVE_RUNTIME
    if (R_borrowed(rho))
        return R_live_lookup(rho, symbol, LIVE_EXISTS) == R_TrueValue;
#endif
    if (TYPEOF(rho) == NILSXP)
	error(_("use of NULL environment is defunct"));

    if (rho == R_BaseNamespace || rho == R_BaseEnv)
	return SYMBOL_HAS_BINDING(symbol);

    if (rho == R_EmptyEnv)
	return FALSE;

    if(IS_USER_DATABASE(rho)) {
	/* Use the objects function pointer for this symbol. */
	R_ObjectTable *table;
	Rboolean val = FALSE;
	table = (R_ObjectTable *) R_ExternalPtrAddr(HASHTAB(rho));
	if(table->active) {
	    if(thread_udb_exists(table->exists, CHAR(PRINTNAME(symbol)), NULL, table))
		val = TRUE;
	    else
		val = FALSE;
	}
	return(val);
    }
    return frame_binding(rho, symbol) != R_NilValue;
}

attribute_hidden SEXP R_findVarInFrame(SEXP rho, SEXP symbol)
{
    return findVarInFrame3(rho, symbol, TRUE);
}

SEXP findVarInFrame(SEXP rho, SEXP symbol)
{
    return R_findVarInFrame(rho, symbol);
}

/*----------------------------------------------------------------------

  readS3VarsFromFrame

  Reads the S3 meta-variables from a given (single) frame.
  R_UnboundValue marks that respective variable is not present.
  This function is optimized to be fast in the common case when the
  S3 meta-variables are in the expected order and that the frame is
  represented by a pairlist.
*/

attribute_hidden
void readS3VarsFromFrame(SEXP rho,
    SEXP *dotGeneric, SEXP *dotGroup, SEXP *dotClass, SEXP *dotMethod,
    SEXP *dotGenericCallEnv, SEXP *dotGenericDefEnv) {

    if (TYPEOF(rho) == NILSXP ||
	rho == R_BaseNamespace || rho == R_BaseEnv || rho == R_EmptyEnv ||
	IS_USER_DATABASE(rho) || HASHTAB(rho) != R_NilValue) goto slowpath;

    SEXP frame = FRAME(rho);

    /*
    This code speculates there is a specific order of S3 meta-variables.  It
    holds in most (perhaps all non-fabricated) cases.  If at any time this
    ceased to hold, this code will fall back to the slowpath, which may be
    slow but still correct.
    */

    for(;TAG(frame) != R_dot_Generic; frame = CDR(frame))
	if (frame == R_NilValue) goto slowpath;
    *dotGeneric = BINDING_VALUE(frame);
    frame = CDR(frame);

    if (TAG(frame) != R_dot_Class) goto slowpath;
    *dotClass = BINDING_VALUE(frame);
    frame = CDR(frame);

    if (TAG(frame) != R_dot_Method) goto slowpath;
    *dotMethod = BINDING_VALUE(frame);
    frame = CDR(frame);

    if (TAG(frame) != R_dot_Group) goto slowpath;
    *dotGroup = BINDING_VALUE(frame);
    frame = CDR(frame);

    if (TAG(frame) != R_dot_GenericCallEnv) goto slowpath;
    *dotGenericCallEnv = BINDING_VALUE(frame);
    frame = CDR(frame);

    if (TAG(frame) != R_dot_GenericDefEnv) goto slowpath;
    *dotGenericDefEnv = BINDING_VALUE(frame);

    return;

slowpath:
    /* fall back to the slow but general implementation */

    *dotGeneric = R_findVarInFrame(rho, R_dot_Generic);
    *dotClass = R_findVarInFrame(rho, R_dot_Class);
    *dotMethod = R_findVarInFrame(rho, R_dot_Method);
    *dotGroup = R_findVarInFrame(rho, R_dot_Group);
    *dotGenericCallEnv = R_findVarInFrame(rho, R_dot_GenericCallEnv);
    *dotGenericDefEnv = R_findVarInFrame(rho, R_dot_GenericDefEnv);
}


/*----------------------------------------------------------------------

  findVar

  Look up a symbol in an environment.

*/

#ifdef USE_GLOBAL_CACHE
/* A cache miss follows the same search path in either interpreter.
   A user database can call R or supply a temporary cell. Keep that
   lookup on the session and out of the shared cache. */
static SEXP searchGlobalVarLoc(SEXP symbol, bool shared)
{
    SEXP vl, rho;
    Rboolean canCache = TRUE;
    bool ordinary = true;
    for (rho = R_GlobalEnv; rho != R_EmptyEnv; rho = ENCLOS(rho)) {
	if (rho != R_BaseEnv) { /* we won't have R_BaseNamespace */
#ifdef R_LIVE_RUNTIME
            if (database_frame(rho)) {
                if (shared) return NULL;
                ordinary = false;
            }
#endif
	    vl = lookup_frame_location(rho, symbol, &canCache);
	    if (vl != R_NilValue) {
		if (ordinary && canCache)
		    R_AddGlobalCache(symbol, vl);
		return vl;
	    }
	}
	else {
	    if (ordinary && SYMVALUE(symbol) != R_UnboundValue)
		R_AddGlobalCache(symbol, symbol);
	    return symbol;
	}
    }
    return R_NilValue;
}

static R_INLINE SEXP findGlobalVar(SEXP symbol)
{
#ifdef R_LIVE_RUNTIME
    note_seed(R_GlobalEnv, symbol);
#endif
    SEXP loc = findGlobalVarLoc(symbol, false);
    if (loc == symbol) return SYMBOL_BINDING_VALUE(symbol);
    if (loc == R_NilValue) return R_UnboundValue;
    return BINDING_VALUE(loc);
}
#endif

attribute_hidden SEXP R_findVar(SEXP symbol, SEXP rho)
{
    if (TYPEOF(rho) == NILSXP)
	error(_("use of NULL environment is defunct"));

    if (!isEnvironment(rho))
	error(_("argument to '%s' is not an environment"), "findVar");

    while (rho != R_EmptyEnv) {
#ifdef R_LIVE_RUNTIME
        if (R_borrowed(rho)) return R_live_lookup(rho, symbol, LIVE_VALUE);
#endif
#ifdef USE_GLOBAL_CACHE
        if (rho == R_GlobalEnv) return findGlobalVar(symbol);
	SEXP vl = frame_value(rho, symbol, TRUE);
#else
	SEXP vl = R_findVarInFrame(rho, symbol);
#endif
	if (vl != R_UnboundValue) return (vl);
	rho = ENCLOS(rho);
    }
    return R_UnboundValue;
}

SEXP findVar(SEXP symbol, SEXP rho)
{
    return R_findVar(symbol, rho);
}

static SEXP findVarLoc(SEXP symbol, SEXP rho)
{
    SEXP vl;

    if (TYPEOF(rho) == NILSXP)
	error(_("use of NULL environment is defunct"));

    if (!isEnvironment(rho))
	error(_("argument to '%s' is not an environment"), "findVarLoc");

    while (rho != R_EmptyEnv) {
#ifdef R_LIVE_RUNTIME
        /* A non-local replacement reads the value and later calls
           setVar. Only a private cell can carry its pending flag. */
        if (R_borrowed(rho)) return R_NilValue;
#endif
#ifdef USE_GLOBAL_CACHE
        if (rho == R_GlobalEnv) return findGlobalVarLoc(symbol, false);
#endif
	vl = findVarLocInFrame(rho, symbol, NULL);
	if (vl != R_NilValue) return vl;
	rho = ENCLOS(rho);
    }
    return R_NilValue;
}

R_varloc_t R_findVarLoc(SEXP symbol, SEXP rho)
{
    SEXP binding = findVarLoc(symbol, rho);
    R_varloc_t val;
    val.cell = binding == R_NilValue ? NULL : binding;
    return val;
}


/*----------------------------------------------------------------------

  findVar1

  Look up a symbol in an environment.  Ignore any values which are
  not of the specified type.

*/

attribute_hidden SEXP
findVar1(SEXP symbol, SEXP rho, SEXPTYPE mode, int inherits)
{
    SEXP vl;
    while (rho != R_EmptyEnv) {
	vl = R_findVarInFrame(rho, symbol);
	if (vl != R_UnboundValue) {
	    if (mode == ANYSXP) return vl;
	    if (TYPEOF(vl) == PROMSXP) {
		PROTECT(vl);
		vl = eval(vl, rho);
		UNPROTECT(1);
	    }
	    if (TYPEOF(vl) == mode) return vl;
	    if (mode == FUNSXP && (TYPEOF(vl) == CLOSXP ||
				   TYPEOF(vl) == BUILTINSXP ||
				   TYPEOF(vl) == SPECIALSXP))
		return (vl);
	}
	if (inherits)
	    rho = ENCLOS(rho);
	else
	    return (R_UnboundValue);
    }
    return (R_UnboundValue);
}

/*
 *  ditto, but check *mode* not *type*
 */

static SEXP
findVar1mode(SEXP symbol, SEXP rho, SEXPTYPE mode, Rboolean wants_S4,
	     int inherits, Rboolean doGet)
{
    SEXP vl;
    int tl;
    if (mode == INTSXP) mode = REALSXP;
    if (mode == FUNSXP || mode ==  BUILTINSXP || mode == SPECIALSXP)
	mode = CLOSXP;
    while (rho != R_EmptyEnv) {
	if (! doGet && mode == ANYSXP)
	    vl = R_existsVarInFrame(rho, symbol) ? R_NilValue : R_UnboundValue;
	else
	    vl = findVarInFrame3(rho, symbol, doGet);

	if (vl != R_UnboundValue) {
	    if (mode == ANYSXP) return vl;
	    if (TYPEOF(vl) == PROMSXP) {
		PROTECT(vl);
		vl = eval(vl, rho);
		UNPROTECT(1);
	    }
	    tl = TYPEOF(vl);
	    if (tl == INTSXP) tl = REALSXP;
	    if (tl == FUNSXP || tl ==  BUILTINSXP || tl == SPECIALSXP)
		tl = CLOSXP;
	    if (tl == mode) {
		if (tl == OBJSXP) {
		    if ((wants_S4 && IS_S4_OBJECT(vl)) ||
			(! wants_S4 && ! IS_S4_OBJECT(vl)))
			return vl;
		}
		else return vl;
	    }
	}
	if (inherits)
	    rho = R_ParentEnv(rho);
	else
	    return (R_UnboundValue);
    }
    return (R_UnboundValue);
}


/*
   ddVal ("dot-dot-value"):
   a function to take a name and determine if it is of the form
   ..x where x is an integer; if so x is returned otherwise 0 is returned
*/
static int ddVal(SEXP symbol)
{
    const char *buf;
    char *endp;
    int rval;

    buf = CHAR(PRINTNAME(symbol));
    if( !strncmp(buf,"..",2) && strlen(buf) > 2 ) {
	buf += 2;
	rval = (int) strtol(buf, &endp, 10);
	if( *endp != '\0')
	    return 0;
	else
	    return rval;
    }
    return 0;
}

/*----------------------------------------------------------------------
  ddfindVar

  This function fetches the variables ..1, ..2, etc from the first
  frame of the environment passed as the second argument to ddfindVar.
  These variables are implicitly defined whenever a ... object is
  created.

  To determine values for the variables we first search for an
  explicit definition of the symbol, them we look for a ... object in
  the frame and then walk through it to find the appropriate values.

  If no value is obtained we return R_UnboundValue.

  It is an error to specify a .. index longer than the length of the
  ... object the value is sought in.

*/

#define length_DOTS(_v_) (TYPEOF(_v_) == DOTSXP ? length(_v_) : 0)

/* Walk parent environments to find the first one containing a proper `...` */
SEXP R_findDotsEnv(SEXP env)
{
    while (env != R_EmptyEnv) {
#ifdef R_LIVE_RUNTIME
        if (R_borrowed(env)) return R_live_lookup(env, R_DotsSymbol, LIVE_DOTS);
#endif
	SEXP vl = R_findVarInFrame(env, R_DotsSymbol);
	if (vl != R_UnboundValue &&
	    (vl == R_MissingArg || TYPEOF(vl) == DOTSXP))
	    return env;
	env = ENCLOS(env);
    }
    return R_EmptyEnv;
}

Rboolean R_DotsExist(SEXP env)
{
    SEXP vl = R_findVarInFrame(env, R_DotsSymbol);
    return vl != R_UnboundValue &&
	(vl == R_MissingArg || TYPEOF(vl) == DOTSXP);
}

static SEXP resolveDotsEnv(SEXP env, Rboolean inherits)
{
    return inherits ? R_findDotsEnv(env) : env;
}

attribute_hidden SEXP do_dotsExist(SEXP call, SEXP op, SEXP args, SEXP env)
{
    checkArity(op, args);
    SEXP rho = resolveDotsEnv(CAR(args), asLogical(CADR(args)));
    return ScalarLogical(R_DotsExist(rho));
}

/* Frame-only: does not search parent environments */
static SEXP ddfindInFrame(int i, SEXP rho)
{
    if(i <= 0)
	error(_("indexing '...' with non-positive index %d"), i);
    SEXP vl = R_findVarInFrame(rho, R_DotsSymbol);
    if (vl != R_UnboundValue) {
	if (TYPEOF(vl) != DOTSXP && vl != R_MissingArg)
	    error(_("bad ... value"));
	if (length_DOTS(vl) >= i) {
	    vl = nthcdr(vl, i - 1);
	    return(CAR(vl));
	}
	else // length(...) < i
	    error(ngettext("the ... list contains fewer than %d element",
			   "the ... list contains fewer than %d elements", i),
                  i);
    }
    else error(_("..%d used in an incorrect context, no ... to look in"), i);

    return R_NilValue;
}

static SEXP ddfind(int i, SEXP rho)
{
    return ddfindInFrame(i, R_findDotsEnv(rho));
}

attribute_hidden
SEXP ddfindVar(SEXP symbol, SEXP rho)
{
    int i = ddVal(symbol);
    return ddfind(i, rho);
}

SEXP R_DotsElt(int i, SEXP env)
{
    SEXP val = ddfindInFrame(i, env);
    if (TYPEOF(val) == PROMSXP || val == R_MissingArg)
	return eval(val, env);
    else
	return val;
}

attribute_hidden SEXP do_dotsElt(SEXP call, SEXP op, SEXP args, SEXP env)
{
    checkArity(op, args);
    check1arg(args, call, "n");

    SEXP si = CAR(args);
    if (! isNumeric(si) || XLENGTH(si) != 1)
	errorcall(call, _("indexing '...' with an invalid index"));
    int i = asInteger(si);
    return R_DotsElt(i, R_findDotsEnv(env));
}

int R_DotsLength(SEXP env)
{
    SEXP vl = R_findVarInFrame(env, R_DotsSymbol);
    if (vl == R_UnboundValue)
	error(_("incorrect context: the current call has no '...' to look in"));
    return length_DOTS(vl);
}

attribute_hidden SEXP do_dotsLength(SEXP call, SEXP op, SEXP args, SEXP env)
{
    checkArity(op, args);
    return ScalarInteger(R_DotsLength(R_findDotsEnv(env)));
}

SEXP R_DotsNames(SEXP env)
{
    SEXP vl = R_findVarInFrame(env, R_DotsSymbol);
    PROTECT(vl);
    if (vl == R_UnboundValue)
	error(_("incorrect context: the current call has no '...' to look in"));
    SEXP out = R_NilValue;
    int n = length_DOTS(vl);
    for(int i = 0; i < n; i++) {
	if(TAG(vl) != R_NilValue) {
	    if(out == R_NilValue) {
		// this fills 'out' with ""
		PROTECT(out = allocVector(STRSXP, n));
	    }
	    SET_STRING_ELT(out, i, PRINTNAME(TAG(vl)));
	}
        vl = CDR(vl);
    }
    if(out != R_NilValue)
        UNPROTECT(1); // out
    UNPROTECT(1); // vl
    return out;
}

attribute_hidden SEXP do_dotsNames(SEXP call, SEXP op, SEXP args, SEXP env)
{
    checkArity(op, args);
    return R_DotsNames(R_findDotsEnv(env));
}

R_DotType_t R_GetDotType(int i, SEXP env)
{
    SEXP value = ddfindInFrame(i, env);
    if (value == R_MissingArg) return R_DotTypeMissing;
    if (TYPEOF(value) != PROMSXP) return R_DotTypeValue;

    R_BindingType_t type;
    promise_info(promiseUnwrap(value), BIND_TYPE, &type);
    return type == R_BindingTypeForced ? R_DotTypeForced : R_DotTypeDelayed;
}

static SEXP dot_field(int i, SEXP env, BindingField field, R_BindingType_t expected)
{
    SEXP value = ddfindInFrame(i, env);
    if (TYPEOF(value) == PROMSXP) {
        R_BindingType_t type;
        SEXP result = promise_info(promiseUnwrap(value), field, &type);
        if (type == expected) return result;
    }
    if (expected == R_BindingTypeForced) error(_("not a forced ... element"));
    error(_("not a delayed ... element"));
}

SEXP R_DotDelayedExpression(int i, SEXP env)
{
    return dot_field(i, env, BIND_EXPR, R_BindingTypeDelayed);
}

SEXP R_DotDelayedEnvironment(int i, SEXP env)
{
    return dot_field(i, env, BIND_ENV, R_BindingTypeDelayed);
}

SEXP R_DotForcedExpression(int i, SEXP env)
{
    return dot_field(i, env, BIND_EXPR, R_BindingTypeForced);
}

attribute_hidden SEXP do_dotType(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    int i = asInteger(CAR(args));
    SEXP env = resolveDotsEnv(CADR(args), asLogical(CADDR(args)));
    switch(R_GetDotType(i, env)) {
    case R_DotTypeValue: return mkString("value");
    case R_DotTypeMissing: return mkString("missing");
    case R_DotTypeDelayed: return mkString("delayed");
    case R_DotTypeForced: return mkString("forced");
    default: error("unknown dot type; should not happen");
    }
}

attribute_hidden SEXP do_dotDelayedExpr(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    int i = asInteger(CAR(args));
    SEXP env = resolveDotsEnv(CADR(args), asLogical(CADDR(args)));
    return R_DotDelayedExpression(i, env);
}

attribute_hidden SEXP do_dotDelayedEnv(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    int i = asInteger(CAR(args));
    SEXP env = resolveDotsEnv(CADR(args), asLogical(CADDR(args)));
    return R_DotDelayedEnvironment(i, env);
}

attribute_hidden SEXP do_dotForcedExpr(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    int i = asInteger(CAR(args));
    SEXP env = resolveDotsEnv(CADR(args), asLogical(CADDR(args)));
    return R_DotForcedExpression(i, env);
}

/* .Internal wrappers for dots accessors taking explicit `env` and `inherits` */

attribute_hidden SEXP do_CDotsLength(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP env = resolveDotsEnv(CAR(args), asLogical(CADR(args)));
    return ScalarInteger(R_DotsLength(env));
}

attribute_hidden SEXP do_CDotsNames(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP env = resolveDotsEnv(CAR(args), asLogical(CADR(args)));
    return R_DotsNames(env);
}

attribute_hidden SEXP do_CDotsElt(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    int i = asInteger(CAR(args));
    SEXP env = resolveDotsEnv(CADR(args), asLogical(CADDR(args)));
    return R_DotsElt(i, env);
}

#undef length_DOTS

/*----------------------------------------------------------------------

  dynamicfindVar

  This function does a variable lookup, but uses dynamic scoping rules
  rather than the lexical scoping rules used in findVar.

  Return R_UnboundValue if the symbol isn't located and the calling
  function needs to handle the errors.

*/

#ifdef UNUSED
SEXP dynamicfindVar(SEXP symbol, RCNTXT *cptr)
{
    SEXP vl;
    while (cptr != R_ToplevelContext) {
	if (cptr->callflag & CTXT_FUNCTION) {
	    vl = R_findVarInFrame(cptr->cloenv, symbol);
	    if (vl != R_UnboundValue) return vl;
	}
	cptr = cptr->nextcontext;
    }
    return R_UnboundValue;
}
#endif



/*----------------------------------------------------------------------

  findFun

  Search for a function in an environment This is a specially modified
  version of findVar which ignores values its finds if they are not
  functions.

 [ NEEDED: This needs to be modified so that a search for an arbitrary mode can
  be made.  Then findVar and findFun could become same function.]

  This could call findVar1.  NB: they behave differently on failure.
*/

attribute_hidden
SEXP findFun3(SEXP symbol, SEXP rho, SEXP call)
{
    SEXP vl;

    /* If the symbol is marked as special, skip to the first
       environment that might contain such a symbol. */
    if (IS_SPECIAL_SYMBOL(symbol)) {
        while (rho != R_EmptyEnv && NO_SPECIAL_SYMBOLS(rho))
	    rho = ENCLOS(rho);
    }

    while (rho != R_EmptyEnv) {
	/* This is not really right.  Any variable can mask a function */
#ifdef R_LIVE_RUNTIME
        if (R_borrowed(rho)) {
            vl = R_live_lookup(rho, symbol, LIVE_FUNCTION);
            if (vl == R_UnboundValue) break;
            if (vl == R_MissingArg) R_live_fail("missing argument '%s'", CHAR(PRINTNAME(symbol)));
            return vl;
        }
#endif
#ifdef USE_GLOBAL_CACHE
	if (rho == R_GlobalEnv)
#ifdef FAST_BASE_CACHE_LOOKUP
	    if (BASE_SYM_CACHED(symbol))
		vl = SYMBOL_BINDING_VALUE(symbol);
	    else
		vl = findGlobalVar(symbol);
#else
	    vl = findGlobalVar(symbol);
#endif
	else
	    vl = frame_value(rho, symbol, TRUE);
#else
	vl = R_findVarInFrame(rho, symbol);
#endif
	if (vl != R_UnboundValue) {
	    if (TYPEOF(vl) == PROMSXP) {
		if (PROMISE_IS_EVALUATED(vl))
		    vl = PRVALUE(vl);
		else {
		    PROTECT(vl);
		    vl = eval(vl, rho);
		    UNPROTECT(1);
		}
	    }
	    if (TYPEOF(vl) == CLOSXP || TYPEOF(vl) == BUILTINSXP ||
		TYPEOF(vl) == SPECIALSXP)
		return (vl);
	    if (vl == R_MissingArg)
	        R_MissingArgError(symbol, call, "getMissingError");

	}
	rho = ENCLOS(rho);
    }
    errorcall_cpy(call,
                  _("could not find function \"%s\""),
                  EncodeChar(PRINTNAME(symbol)));
    /* NOT REACHED */
    return R_UnboundValue;
}

SEXP findFun(SEXP symbol, SEXP rho)
{
    return findFun3(symbol, rho, R_CurrentExpression);
}

/*----------------------------------------------------------------------

  defineVar

  Assign a value in a specific environment frame.

*/

void defineVar(SEXP symbol, SEXP value, SEXP rho)
{
#ifdef R_LIVE_RUNTIME
    write_seed(rho, symbol, value);
    if (R_borrowed(rho)) {
        R_live->job->value = value;
        R_live_lookup(rho, symbol, LIVE_DEFINE);
        return;
    }
#endif
    int hashcode;
    SEXP frame, c;

    if (value == R_UnboundValue)
	error("attempt to bind a variable to R_UnboundValue");
    /* R_DirtyImage should only be set if assigning to R_GlobalEnv. */
    if (rho == R_GlobalEnv) R_DirtyImage = 1;

    if (rho == R_EmptyEnv)
	error(_("cannot assign values in the empty environment"));

    if(IS_USER_DATABASE(rho)) {
	R_ObjectTable *table;
	table = (R_ObjectTable *) R_ExternalPtrAddr(HASHTAB(rho));
	if(table->assign == NULL)
	    error(_("cannot assign variables to this database"));
	PROTECT(value);
	thread_udb_assign(table->assign, CHAR(PRINTNAME(symbol)), value, table);
	UNPROTECT(1);
#ifdef USE_GLOBAL_CACHE
	if (IS_GLOBAL_FRAME(rho)) R_FlushGlobalCache(symbol);
#endif
	return;
    }

    if (rho == R_BaseNamespace || rho == R_BaseEnv) {
	gsetVar(symbol, value, rho);
    } else {
	if (IS_SPECIAL_SYMBOL(symbol))
	    UNSET_NO_SPECIAL_SYMBOLS(rho);

	if (HASHTAB(rho) == R_NilValue) {
	    /* First check for an existing binding */
	    frame = FRAME(rho);
	    while (frame != R_NilValue) {
		if (TAG(frame) == symbol) {
		    SET_BINDING_VALUE(frame, value);
		    SET_MISSING(frame, 0);	/* Over-ride */
		    return;
		}
		frame = CDR(frame);
	    }
	    if (FRAME_IS_LOCKED(rho))
		error(_("cannot add bindings to a locked environment"));
	    SEXP cell = CONS(value, FRAME(rho));
	    SET_TAG(cell, symbol);
	    R_TABLE_UPDATE(SET_FRAME(rho, cell));
	}
	else {
	    c = PRINTNAME(symbol);
	    hashcode = R_symbolHash(c) % HASHSIZE(HASHTAB(rho));
	    R_HashSet(hashcode, symbol, HASHTAB(rho), value,
		      (Rboolean) FRAME_IS_LOCKED(rho));
	    if (R_HashSizeCheck(HASHTAB(rho)))
		R_TABLE_UPDATE(SET_HASHTAB(rho, R_HashResize(HASHTAB(rho))));
	}
#ifdef USE_GLOBAL_CACHE
        /* Invalidate after publishing the cell. No earlier search can
           repopulate the previous location once the update has drained. */
	if (IS_GLOBAL_FRAME(rho)) R_FlushGlobalCache(symbol);
#endif
    }
}

/*----------------------------------------------------------------------

  addMissingVarsToNewEnv

  Add given variables (addVars - list) to given environment (env) unless
  they are already there.  Env is a "new" environment, created by
  NewEnvironment, as in applyClosure (so it list-based).  Slots for vars are
  re-used.  The addVars list itself can have duplicit variables.

  The implementation is performance optimized towards the common case that
  the variables from addVars are not present in env and that addVars does
  not have duplicit variables.
*/

attribute_hidden
void addMissingVarsToNewEnv(SEXP env, SEXP addVars)
{
    if (addVars == R_NilValue) return;

    /* temporary sanity check */
    if (TYPEOF(addVars) == ENVSXP)
	error("additional variables should now be passed as a list, "
	      "not in an environment");

    /* append variables from env after addVars */
    SEXP aprev = addVars;
    SEXP a = CDR(addVars);
    while (a != R_NilValue) {
	aprev = a;
	a = CDR(a);
    }
    SETCDR(aprev, FRAME(env));
    SET_FRAME(env, addVars);

    /* remove duplicates - a variable listed later has precedence over a
       variable listed sooner */
    SEXP end;
    for(end = CDR(addVars); end != R_NilValue; end = CDR(end)) {
	SEXP endTag = TAG(end);
	SEXP sprev = R_NilValue;
	SEXP s;
	for(s = addVars; s != end; s = CDR(s)) {
	    if (TAG(s) == endTag) {
		/* remove variable s from the list, because it is overridden by "end" */
		if (sprev == R_NilValue) {
		    addVars = CDR(s);
		    SET_FRAME(env, addVars);
		} else
		    SETCDR(sprev, CDR(s));
	    } else
		sprev = s;
	}
    }
}

/*----------------------------------------------------------------------

  setVarInFrame

  Assign a new value to an existing symbol in a frame.
  Return the symbol if successful and R_NilValue if not.

  [ Taken static in 2.4.0: not called for emptyenv or baseenv. ]
*/

static SEXP setVarInFrame(SEXP rho, SEXP symbol, SEXP value)
{
    require_local_frame(rho);
    int hashcode;
    SEXP frame, c;

    /* R_DirtyImage should only be set if assigning to R_GlobalEnv. */
    if (rho == R_GlobalEnv) R_DirtyImage = 1;
    if (rho == R_EmptyEnv) return R_NilValue;

    if(IS_USER_DATABASE(rho)) {
	/* FIXME: This does not behave as described */
	R_ObjectTable *table;
	table = (R_ObjectTable *) R_ExternalPtrAddr(HASHTAB(rho));
	if(table->assign == NULL)
	    error(_("cannot assign variables to this database"));
	PROTECT(value);
	SEXP result = thread_udb_assign(table->assign, CHAR(PRINTNAME(symbol)), value, table);
	UNPROTECT(1);
	return(result);
    }

    if (rho == R_BaseNamespace || rho == R_BaseEnv) {
	if (SYMVALUE(symbol) == R_UnboundValue) return R_NilValue;
	SET_SYMBOL_BINDING_VALUE(symbol, value);
	return symbol;
    }

    if (HASHTAB(rho) == R_NilValue) {
	frame = FRAME(rho);
	while (frame != R_NilValue) {
	    if (TAG(frame) == symbol) {
		SET_BINDING_VALUE(frame, value);
		SET_MISSING(frame, 0);	/* same as defineVar */
		return symbol;
	    }
	    frame = CDR(frame);
	}
    } else {
	/* Do the hash table thing */
	c = PRINTNAME(symbol);
	hashcode = R_symbolHash(c) % HASHSIZE(HASHTAB(rho));
	frame = R_HashGetLoc(hashcode, symbol, HASHTAB(rho));
	if (frame != R_NilValue) {
	    SET_BINDING_VALUE(frame, value);
	    SET_MISSING(frame, 0);	/* same as defineVar */
	    return symbol;
	}
    }
    return R_NilValue; /* -Wall */
}


/*----------------------------------------------------------------------

    setVar

    Assign a new value to bound symbol.	 Note this does the "inherits"
    case.  I.e. it searches frame-by-frame for a symbol and binds the
    given value to the first symbol encountered.  If no symbol is
    found then a binding is created in the global environment.

    Changed in R 2.4.0 to look in the base environment (previously the
    search stopped befor the base environment, but would (and still
    does) assign into the base namespace if that is on the search and
    the symbol existed there).

*/

void setVar(SEXP symbol, SEXP value, SEXP rho)
{
    SEXP vl;
    while (rho != R_EmptyEnv) {
#ifdef R_LIVE_RUNTIME
        write_seed(rho, symbol, value);
        if (R_borrowed(rho)) {
            R_live->job->value = value;
            R_live_lookup(rho, symbol, LIVE_SET);
            if (R_live->job->mode == LIVE_EXCLUSIVE) break;
            return;
        }
#endif
	vl = setVarInFrame(rho, symbol, value);
	if (vl != R_NilValue) return;
	rho = ENCLOS(rho);
    }
    defineVar(symbol, value, R_GlobalEnv);
}



/*----------------------------------------------------------------------

  gsetVar

  Assignment in the base environment. Here we assign directly into
  the base environment.

*/

void gsetVar(SEXP symbol, SEXP value, SEXP rho)
{
    if (FRAME_IS_LOCKED(rho)) {
	if(SYMVALUE(symbol) == R_UnboundValue)
	    error(_("cannot add binding of '%s' to the base environment"),
		  CHAR(PRINTNAME(symbol)));
    }
#ifdef USE_GLOBAL_CACHE
    R_FlushGlobalCache(symbol);
#endif
    SET_SYMBOL_BINDING_VALUE(symbol, value);
}

/* get environment from a subclass if possible; else return NULL */
#define simple_as_environment(arg) (IS_S4_OBJECT(arg) && (TYPEOF(arg) == OBJSXP) ? R_getS4DataSlot(arg, ENVSXP) : R_NilValue)



/*----------------------------------------------------------------------

  do_assign : .Internal(assign(x, value, envir, inherits))

*/
attribute_hidden SEXP do_assign(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP name=R_NilValue, val, aenv;
    int ginherits = 0;
    checkArity(op, args);

    if (!isString(CAR(args)) || length(CAR(args)) == 0)
	error(_("invalid first argument"));
    else {
	if (length(CAR(args)) > 1)
	    warning(_("only the first element is used as variable name"));
	name = installTrChar(STRING_ELT(CAR(args), 0));
    }
    PROTECT(val = CADR(args));
    aenv = CADDR(args);
    if (TYPEOF(aenv) == NILSXP)
	error(_("use of NULL environment is defunct"));
    if (TYPEOF(aenv) != ENVSXP &&
	TYPEOF((aenv = simple_as_environment(aenv))) != ENVSXP)
	error(_("invalid '%s' argument"), "envir");
    ginherits = asLogical(CADDDR(args));
    if (ginherits == NA_LOGICAL)
	error(_("invalid '%s' argument"), "inherits");
    if (ginherits)
	setVar(name, val, aenv);
    else
	defineVar(name, val, aenv);
    UNPROTECT(1);
    return val;
}


/**
 * do_list2env : .Internal(list2env(x, envir))
  */
attribute_hidden SEXP do_list2env(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP x, xnms, envir;
    int n;
    checkArity(op, args);

    if (TYPEOF(CAR(args)) != VECSXP)
	error(_("first argument must be a named list"));
    x = CAR(args);
    n = LENGTH(x);
    xnms = getAttrib(x, R_NamesSymbol);
    PROTECT(xnms);
    if (n && (TYPEOF(xnms) != STRSXP || LENGTH(xnms) != n))
	error(_("names(x) must be a character vector of the same length as x"));
    envir = CADR(args);
    if (TYPEOF(envir) != ENVSXP)
	error(_("'envir' argument must be an environment"));

    for(int i = 0; i < n; i++) {
	SEXP name = installTrChar(STRING_ELT(xnms, i));
	defineVar(name, lazy_duplicate(VECTOR_ELT(x, i)), envir);
    }
    UNPROTECT(1); /* xnms */

    return envir;
}


/*----------------------------------------------------------------------

  do_remove

  There are three arguments to do_remove; a list of names to remove,
  an optional environment (if missing set it to R_GlobalEnv) and
  inherits, a logical indicating whether to look in the parent env if
  a symbol is not found in the supplied env.  This is ignored if
  environment is not specified.

*/

static int RemoveVariable(SEXP name, int hashcode, SEXP env)
{
    int found;
    SEXP list;

#ifdef R_LIVE_RUNTIME
    write_seed(env, name, R_NilValue);
    if (R_borrowed(env))
        return R_live_lookup(env, name, LIVE_REMOVE) == R_TrueValue;
#endif
    if (env == R_BaseNamespace)
	error(_("cannot remove variables from base namespace"));
    if (env == R_BaseEnv)
	error(_("cannot remove variables from the base environment"));
    if (env == R_EmptyEnv)
	error(_("cannot remove variables from the empty environment"));
    if (FRAME_IS_LOCKED(env))
	error(_("cannot remove bindings from a locked environment"));

    if(IS_USER_DATABASE(env)) {
	R_ObjectTable *table;
	table = (R_ObjectTable *) R_ExternalPtrAddr(HASHTAB(env));
	if(table->remove == NULL)
	    error(_("cannot remove variables from this database"));
	return(thread_udb_remove(table->remove, CHAR(PRINTNAME(name)), table));
    }

    bool outer = R_begin_table_update();
    if (IS_HASHED(env)) {
	R_HashDelete(hashcode, name, env, &found);
#ifdef USE_GLOBAL_CACHE
	if (found && IS_GLOBAL_FRAME(env))
	    R_FlushGlobalCache(name);
#endif
    } else {
	list = RemoveFromList(name, FRAME(env), &found);
	if (found) {
	    if(env == R_GlobalEnv) R_DirtyImage = 1;
	    SET_FRAME(env, list);
#ifdef USE_GLOBAL_CACHE
	    if (IS_GLOBAL_FRAME(env))
		R_FlushGlobalCache(name);
#endif
	}
    }
    R_end_table_update(outer);
    return found;
}

attribute_hidden SEXP do_remove(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    /* .Internal(remove(list, envir, inherits)) */

    checkArity(op, args);

    SEXP name = CAR(args);
    if(TYPEOF(name) == NILSXP) return R_NilValue;
    if (!isString(name))
	error(_("invalid first argument"));
    args = CDR(args);

    SEXP envarg = CAR(args);
    if (TYPEOF(envarg) == NILSXP)
	error(_("use of NULL environment is defunct"));
    if (TYPEOF(envarg) != ENVSXP &&
	TYPEOF((envarg = simple_as_environment(envarg))) != ENVSXP)
	error(_("invalid '%s' argument"), "envir");
    args = CDR(args);

    int ginherits = asLogical(CAR(args));
    if (ginherits == NA_LOGICAL)
	error(_("invalid '%s' argument"), "inherits");

    for (int i = 0, done = 0; i < LENGTH(name); i++) {
	SEXP tsym = installTrChar(STRING_ELT(name, i));
	int hashcode;
	if( !HASHASH(PRINTNAME(tsym)) )
	    hashcode = R_Newhashpjw(CHAR(PRINTNAME(tsym)));
	else
	    hashcode = HASHVALUE(PRINTNAME(tsym));
	SEXP tenv = envarg;
	while (tenv != R_EmptyEnv) {
	    done = RemoveVariable(tsym, hashcode, tenv);
	    if (done || !ginherits)
		break;
	    tenv = CDR(tenv);
	}
	if (!done)
	    warning(_("object '%s' not found"), EncodeChar(PRINTNAME(tsym)));
    }
    return R_NilValue;
}

void R_removeVarFromFrame(SEXP name, SEXP env)
{
    int hashcode = -1;

    if (TYPEOF(env) == NILSXP)
	error(_("use of NULL environment is defunct"));

    if (!isEnvironment(env))
	error(_("argument to '%s' is not an environment"), "R_removeVarFromFrame");

    if (TYPEOF(name) != SYMSXP)
	error(_("not a symbol"));

#ifdef R_LIVE_RUNTIME
    write_seed(env, name, R_NilValue);
    if (R_borrowed(env)) {
        R_live_lookup(env, name, LIVE_REMOVE);
        return;
    }
#endif
    if (IS_HASHED(env)) {
	if( !HASHASH(PRINTNAME(name)))
	    hashcode = R_Newhashpjw(CHAR(PRINTNAME(name)));
	else
	    hashcode = HASHVALUE(PRINTNAME(name));
    }
    RemoveVariable(name, hashcode, env);
}


/*----------------------------------------------------------------------

  do_get

  This function returns the SEXP associated with the character
  argument.  It needs the environment of the calling function as a
  default.

      exists (x, envir, mode, inherits)
      get    (x, envir, mode, inherits)
      get0   (x, envir, mode, inherits, value_if_not_exists)
*/

static SEXPTYPE str2mode(const char *modestr, Rboolean *pS4)
{
    if (!strcmp(modestr, "function"))
	return FUNSXP;
    else if (!strcmp(modestr, "S4")) {
	if (pS4 != NULL)
	    *pS4 = TRUE;
	return OBJSXP;
    }
    else {
	SEXPTYPE gmode = str2type(modestr);
	if(gmode == (SEXPTYPE) (-1))
	    error(_("invalid '%s' argument '%s'"), "mode", modestr);
	return gmode;
    }
}

attribute_hidden SEXP do_get(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP rval, genv, t1 = R_NilValue;
    int ginherits = 0, where;
    checkArity(op, args);

    /* The first arg is the object name */
    /* It must be present and a non-empty string */

    if (TYPEOF(CAR(args)) == SYMSXP)
	t1 = CAR(args);
    else if (isValidStringF(CAR(args))) {
	if (XLENGTH(CAR(args)) > 1)
	    error(_("first argument has length > 1"));
	t1 = installTrChar(STRING_ELT(CAR(args), 0));
    }
    else
	error(_("invalid first argument"));

    /* envir :	originally, the "where=" argument */

    if (TYPEOF(CADR(args)) == ENVSXP)
	genv = CADR(args);
    else if (TYPEOF(CADR(args)) == REALSXP || TYPEOF(CADR(args)) == INTSXP) {
	where = asInteger(CADR(args));
	genv = R_sysframe(where, R_GlobalContext);
    }
    else if (TYPEOF(CADR(args)) == NILSXP) {
	error(_("use of NULL environment is defunct"));
	genv = R_NilValue;  /* -Wall */
    }
    else if(TYPEOF((genv = simple_as_environment(CADR(args)))) != ENVSXP) {
	error(_("invalid '%s' argument"), "envir");
	genv = R_NilValue;  /* -Wall */
    }

    /* mode :  The mode of the object being sought */

    /* as from R 1.2.0, this is the *mode*, not the *typeof* aka
       storage.mode.
    */

    SEXPTYPE gmode;
    Rboolean wants_S4 = FALSE;
    if (isString(CADDR(args)))
	gmode = str2mode(CHAR(STRING_ELT(CADDR(args), 0)), &wants_S4);
    else {
	error(_("invalid '%s' argument"), "mode");
	gmode = FUNSXP;/* -Wall */
    }

    ginherits = asLogical(CADDDR(args));
    if (ginherits == NA_LOGICAL)
	error(_("invalid '%s' argument"), "inherits");

    /* Search for the object */
    rval = findVar1mode(t1, genv, gmode, wants_S4, ginherits,
			(Rboolean) PRIMVAL(op));
    if (rval == R_MissingArg) { // signal a *classed* error:
	R_MissingArgError(t1, call, "getMissingError");
    }

    switch (PRIMVAL(op) ) {
    case 0: // exists(.) :
	return ScalarLogical(rval != R_UnboundValue);
	break;

    case 1: // have get(.)
	if (rval == R_UnboundValue) {
	    if (gmode == ANYSXP)
		error(_("object '%s' not found"), EncodeChar(PRINTNAME(t1)));
	    else
		error(_("object '%s' of mode '%s' was not found"),
		      CHAR(PRINTNAME(t1)),
		      CHAR(STRING_ELT(CADDR(args), 0))); /* ASCII */
	}

#     define GET_VALUE(rval) do {				\
	    /* We need to evaluate if it is a promise */	\
	    if (TYPEOF(rval) == PROMSXP) {			\
		PROTECT(rval);					\
		rval = eval(rval, genv);			\
		UNPROTECT(1);					\
	    }							\
	    ENSURE_NAMED(rval);					\
	} while (0)

	GET_VALUE(rval);
	break;

    case 2: // get0(.)
	if (rval == R_UnboundValue)
	    return CAD4R(args);// i.e.  value_if_not_exists
	GET_VALUE(rval);
	break;
    }
    return rval;
}
#undef GET_VALUE

static SEXP mget_value(SEXP rval, const char *name, SEXP env,
		       SEXP ifnotfound, SEXP enclos)
{
    if (rval == R_UnboundValue) {
	if( isFunction(ifnotfound) ) {
	    SEXP var = PROTECT(mkString(name));
	    SEXP R_fcall = PROTECT(lang2(ifnotfound, var));
	    rval = eval(R_fcall, enclos);
	    UNPROTECT(2);
	} else
	    rval = ifnotfound;
    }

    /* We need to evaluate if it is a promise */
    if (TYPEOF(rval) == PROMSXP) {
	PROTECT(rval);
	rval = eval(rval, env);
	UNPROTECT(1);
    }
    ENSURE_NAMED(rval);
    return rval;
}


/** mget(): get multiple values from an environment
 *
 * .Internal(mget(x, envir, mode, ifnotfound, inherits))
 *
 * @return  a list of the same length as x, a character vector (of names).
 */
attribute_hidden SEXP do_mget(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP ans, env, x, mode, ifnotfound;
    int ginherits = 0, nvals, nmode, nifnfnd;

    checkArity(op, args);

    x = CAR(args);

    nvals = length(x);

    /* The first arg is the object name */
    /* It must be present and a string */
    if (!isString(x) )
	error(_("invalid first argument"));
    for(int i = 0; i < nvals; i++)
	if( isNull(STRING_ELT(x, i)) || !CHAR(STRING_ELT(x, 0))[0] )
	    error(_("invalid name in position %d"), i+1);

    env = CADR(args);
    if (ISNULL(env)) {
	error(_("use of NULL environment is defunct"));
    } else if( !isEnvironment(env) )
	error(_("second argument must be an environment"));

    mode = CADDR(args);
    nmode = length(mode);
    if( !isString(mode) )
	error(_("invalid '%s' argument"), "mode");

    if( nmode != nvals && nmode != 1 )
	error(_("wrong length for '%s' argument"), "mode");

    PROTECT(ifnotfound = coerceVector(CADDDR(args), VECSXP));
    nifnfnd = length(ifnotfound);
    if( !isVector(ifnotfound) )
	error(_("invalid '%s' argument"), "ifnotfound");

    if( nifnfnd != nvals && nifnfnd != 1 )
	error(_("wrong length for '%s' argument"), "ifnotfound");

    ginherits = asLogical(CAD4R(args));
    if (ginherits == NA_LOGICAL)
	error(_("invalid '%s' argument"), "inherits");

    PROTECT(ans = allocVector(VECSXP, nvals));

    int nprotect = 2;
#ifdef R_LIVE_RUNTIME
    SEXP query = NULL, group = NULL;
    /* Group ordinary name reads in one shared frame. A mode filter,
       inherited search or computed element needs the usual evaluation
       order on the worker. */
    if (nvals > 1 && R_borrowed(env) && !ginherits && nmode == 1 &&
	!ALTREP(x) && !ALTREP(mode) && !ALTREP(ifnotfound) &&
	!strcmp(CHAR(STRING_ELT(mode, 0)), "any")) {
	query = PROTECT(list4(x, ifnotfound, R_NilValue, R_NilValue));
	nprotect++;
    }
#endif
    for(int i = 0; i < nvals; i++) {
	Rboolean wants_S4 = FALSE;
	const char *modestr = CHAR(STRING_ELT(CADDR(args), i % nmode));
	SEXPTYPE gmode = str2mode(modestr, &wants_S4);
	SEXP nf = VECTOR_ELT(ifnotfound, i % nifnfnd);
	const char *name = translateChar(STRING_ELT(x, i));
	SEXP value;
#ifdef R_LIVE_RUNTIME
	if (query && !group && R_live_heap) {
	    SETCADDR(query, ScalarInteger(i));
	    group = R_live_lookup(env, query, LIVE_MGET);
	    if (group) SETCADDDR(query, group);
	    else query = NULL; /* continue with individual lookups after a promise */
	}
	if (group) {
	    value = VECTOR_ELT(group, i);
	    if (value == R_UnboundValue && mget_needs_eval(nf)) group = NULL;
	}
	else
#endif
	    value = findVar1mode(install(name), env, gmode, wants_S4, ginherits, 1);
	SEXP ans_i = mget_value(value, name, env, nf, rho);
	SET_VECTOR_ELT(ans, i, lazy_duplicate(ans_i));
    }

    setAttrib(ans, R_NamesSymbol, lazy_duplicate(x));
    UNPROTECT(nprotect);
    return(ans);
}

// In Rinternals.h
SEXP R_getVarEx(SEXP sym, SEXP rho, Rboolean inherits, SEXP ifnotfound)
{
    if (TYPEOF(sym) != SYMSXP)
	error(_("first argument to '%s' must be a symbol"), __func__);
    if (TYPEOF(rho) != ENVSXP)
	error(_("second argument to '%s' must be an environment"), __func__);

    SEXP val = inherits ? R_findVar(sym, rho) : R_findVarInFrame(rho, sym);
    if (val == R_MissingArg)
	R_MissingArgError_c(EncodeChar(PRINTNAME(sym)), getLexicalCall(rho), "getVarExError");
    else if (val == R_UnboundValue)
	return ifnotfound;
    else if (TYPEOF(val) == PROMSXP) {
	PROTECT(val);
	val = eval(val, rho);
	UNPROTECT(1);
    }
    return val;
}

// In Rinternals.h
SEXP R_getVar(SEXP sym, SEXP rho, Rboolean inherits)
{
    SEXP val = R_getVarEx(sym, rho, inherits, R_UnboundValue);
    if (val == R_UnboundValue)
	error(_("object '%s' not found"), EncodeChar(PRINTNAME(sym)));
    return val;
}


/*----------------------------------------------------------------------

  do_missing

  This function tests whether the symbol passed as its first argument
  is a missing argument to the current closure.  rho is the
  environment that missing was called from.

  R_isMissing is called on the not-yet-evaluated value of an argument,
  if this is a symbol, as it could be a missing argument that has been
  passed down.  So 'symbol' is the promise value, and 'rho' its
  evaluation argument.

  It is also called in arithmetic.c. for e.g. do_log
*/

static SEXP findRootPromise(SEXP p) {
    while (TYPEOF(p) == PROMSXP) {
#ifdef R_LIVE_RUNTIME
        if (R_borrowed(p)) break;
#endif
        if (TYPEOF(PREXPR(p)) != PROMSXP) break;
        p = PREXPR(p);
    }
    return p;
}

/* A promise under evaluation is recursive only for the interpreter
   forcing it. For a parked reader the session maintains that list
   in job->forcing. NULL denotes a local check on its own pending stack. */
static bool pending_here(SEXP p, SEXP forcing)
{
#ifdef R_LIVE_RUNTIME
    if (!forcing) {
        if (R_private_heap() || !R_live_jobs) return true;
        for (RPRSTACK *s = R_PendingPromises; s; s = s->next)
            if (s->promise == p) return true;
        if (!R_live) return false;
        forcing = R_live->job->forcing;
    }
    for (SEXP q = forcing; q != R_NilValue; q = CDR(q))
        if (CAR(q) == p) return true;
    return false;
#else
    return true;
#endif
}

static Rboolean missing_chain(SEXP symbol, SEXP rho, SEXP forcing,
                              SEXP checkpoint, unsigned int depth)
{
    int ddv=0;
    SEXP vl, s;

    if (symbol == R_MissingArg) /* Yes, this can happen */
	return TRUE;

    /* check for infinite recursion */
    R_CheckStack();

    if (DDVAL(symbol)) {
	s = R_DotsSymbol;
	ddv = ddVal(symbol);
    }
    else
	s = symbol;

    if (rho == R_BaseEnv || rho == R_BaseNamespace)
	return FALSE;  /* is this really the right thing to do? LT */

#ifdef R_LIVE_RUNTIME
    if (R_borrowed(rho))
        return R_live_lookup(rho, symbol, LIVE_MISSING) == R_TrueValue;
#endif
    vl = findVarLocInFrame(rho, s, NULL);
    if (vl != R_NilValue) {
	if (DDVAL(symbol)) {
	    if (length(CAR(vl)) < ddv || CAR(vl) == R_MissingArg)
		return TRUE;
	    /* defineVar(symbol, value, R_GlobalEnv); */
	    else
		vl = nthcdr(CAR(vl), ddv-1);
	}
	if (MISSING(vl) == 1 ||
	    (BNDCELL_TAG(vl) == 0 && CAR(vl) == R_MissingArg))
	    return TRUE;
	if (IS_ACTIVE_BINDING(vl))
	    return FALSE;
	if (BNDCELL_TAG(vl))
	    return FALSE;
	SEXP p = findRootPromise(CAR(vl));
#ifdef R_LIVE_RUNTIME
        if (TYPEOF(p) == PROMSXP && R_borrowed(p))
            return R_live_lookup(p, R_DotsSymbol, LIVE_MISSING) == R_TrueValue;
#endif
        /* Do not shorten a promise chain in a dots cell another evaluator
           can be reading. */
# ifdef R_LIVE_RUNTIME
        if (!R_live && !R_live_jobs)
# endif
            SETCAR(vl, p);
	if (TYPEOF(p) == PROMSXP && !PROMISE_IS_EVALUATED(p) &&
	    TYPEOF(PREXPR(p)) == SYMSXP) {
            if (PRSEEN(p) == 1 && pending_here(p, forcing)) return TRUE;
            /* Remember one promise at successively doubled depths.
               A cycle eventually revisits it before the next doubling.
               This keeps the walk linear without marking promises. */
            if (p == checkpoint) return TRUE;
            if ((depth & (depth - 1)) == 0) checkpoint = p;
            PROTECT(p);
            Rboolean val = missing_chain(PREXPR(p), PRENV(p), forcing,
                                         checkpoint, depth + 1);
            UNPROTECT(1);
            return val;
	}
	else
	    return FALSE;
    }
    return FALSE;
}

static Rboolean missing_symbol(SEXP symbol, SEXP rho, SEXP forcing)
{
    return missing_chain(symbol, rho, forcing, NULL, 1);
}

attribute_hidden Rboolean R_isMissing(SEXP symbol, SEXP rho)
{
    return missing_symbol(symbol, rho, NULL);
}

/* Report an unbound name to the calling interpreter so its own
   handlers can catch the error, even after publication of rho. */
static SEXP argument_missing(SEXP var, SEXP rho, SEXP forcing)
{
    int ddv = 0;
    SEXP s = var;
    if (DDVAL(var)) {
	ddv = ddVal(var);
	var = R_DotsSymbol;
    }

    SEXP t = findVarLocInFrame(rho, var, NULL);
    if (t != R_NilValue) {
	if (DDVAL(s)) {
	    if (length(CAR(t)) < ddv  || CAR(t) == R_MissingArg) {
		return R_TrueValue;
	    }
	    else
		t = nthcdr(CAR(t), ddv-1);
	}
	if (BNDCELL_TAG(t)) return R_FalseValue;
	if (MISSING(t) || CAR(t) == R_MissingArg) {
	    return R_TrueValue;
	}
    }
    else return R_UnboundValue;

    t = CAR(t);
    if (TYPEOF(t) != PROMSXP) {
	return R_FalseValue;
    }
    // deal with promise :
    t = findRootPromise(t);
#ifdef R_LIVE_RUNTIME
    if (R_borrowed(t))
        return R_live_lookup(t, R_DotsSymbol, LIVE_MISSING);
    if (R_live && PROMISE_IS_EVALUATED(t)) return R_FalseValue;
#endif
    return isSymbol(PREXPR(t)) && missing_symbol(PREXPR(t), PRENV(t), forcing) ?
	R_TrueValue : R_FalseValue;
}

// workhorse of do_missing()  == R's missing(); more generally useful -> ./bind.c
attribute_hidden
Rboolean R_missing(SEXP var, SEXP rho)
{
    SEXP result;
#ifdef R_LIVE_RUNTIME
    if (R_borrowed(rho))
        result = R_live_lookup(rho, var, LIVE_MISSING_ARGUMENT);
    else
#endif
        result = argument_missing(var, rho, NULL);
    if (result == R_UnboundValue)
	error(_("'missing(%s)' did not find an argument"),
	      CHAR(PRINTNAME(DDVAL(var) ? R_DotsSymbol : var)));
    return result == R_TrueValue;
}

/* this is primitive and a SPECIALSXP */
attribute_hidden SEXP do_missing(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    check1arg(args, call, "x");
    SEXP sym = CAR(args);
    if( isString(sym) && length(sym)==1 )
	sym = installTrChar(STRING_ELT(CAR(args), 0));
    if (!isSymbol(sym))
	errorcall(call, _("invalid use of 'missing'"));

    SEXP rval = PROTECT(allocVector(LGLSXP, 1));
    LOGICAL(rval)[0] = R_missing(sym, rho);
    UNPROTECT(1);
    return rval;
}

/*----------------------------------------------------------------------

  do_globalenv

  Returns the current global environment.

*/


attribute_hidden SEXP do_globalenv(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    return R_GlobalEnv;
}

/*----------------------------------------------------------------------

  do_baseenv

  Returns the current base environment.

*/


attribute_hidden SEXP do_baseenv(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    return R_BaseEnv;
}

/*----------------------------------------------------------------------

  do_emptyenv

  Returns the current empty environment.

*/


attribute_hidden SEXP do_emptyenv(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    return R_EmptyEnv;
}


/*----------------------------------------------------------------------

  do_attach

  To attach a list we make up an environment and insert components
  of the list in as the values of this env and install the tags from
  the list as the names.

*/

static void set_attach_frame_value(SEXP p, SEXP s)
{
    if (IS_ACTIVE_BINDING(p))
	R_MakeActiveBinding(TAG(p), CAR(p), s);
    else
	defineVar(TAG(p), lazy_duplicate(CAR(p)), s);
}

attribute_hidden SEXP do_attach(SEXP call, SEXP op, SEXP args, SEXP env)
{
    SEXP name, s, t, x;
    int pos, hsize;
    Rboolean isSpecial;

    checkArity(op, args);

    pos = asInteger(CADR(args));
    if (pos == NA_INTEGER)
	error(_("'pos' must be an integer"));

    name = CADDR(args);
    if (!isValidStringF(name))
	error(_("invalid '%s' argument"), "name");

    isSpecial = IS_USER_DATABASE(CAR(args));

    if(!isSpecial) {
	if (isNewList(CAR(args))) {
	    SETCAR(args, VectorToPairList(CAR(args)));

	    for (x = CAR(args); x != R_NilValue; x = CDR(x))
		if (TAG(x) == R_NilValue)
		    error(_("all elements of a list must be named"));
	    PROTECT(s = allocSExp(ENVSXP));
	    SET_FRAME(s, shallow_duplicate(CAR(args)));
	} else if (isEnvironment(CAR(args))) {
	    SEXP p, loadenv = CAR(args);

	    PROTECT(s = allocSExp(ENVSXP));
	    if (HASHTAB(loadenv) != R_NilValue) {
		int i, n;
		n = length(HASHTAB(loadenv));
		for (i = 0; i < n; i++) {
		    p = VECTOR_ELT(HASHTAB(loadenv), i);
		    while (p != R_NilValue) {
			set_attach_frame_value(p, s);
			p = CDR(p);
		    }
		}
		/* FIXME: duplicate the hash table and assign here */
	    } else {
		for(p = FRAME(loadenv); p != R_NilValue; p = CDR(p))
		    set_attach_frame_value(p, s);
	    }
	} else {
	    error(_("'attach' only works for lists, data frames and environments"));
	    s = R_NilValue; /* -Wall */
	}

	/* Connect FRAME(s) into HASHTAB(s) */
	if (length(s) < HASHMINSIZE)
	    hsize = HASHMINSIZE;
	else
	    hsize = length(s);

	SET_HASHTAB(s, R_NewHashTable(hsize));
	s = R_HashFrame(s);

	/* FIXME: A little inefficient */
	while (R_HashSizeCheck(HASHTAB(s)))
	    SET_HASHTAB(s, R_HashResize(HASHTAB(s)));

    } else { /* is a user object */
	/* Having this here (rather than below) means that the onAttach routine
	   is called before the table is attached. This may not be necessary or
	   desirable. */
	R_ObjectTable *tb = (R_ObjectTable*) R_ExternalPtrAddr(CAR(args));
	if(tb->onAttach)
	    thread_udb_onAttach(tb->onAttach, tb);
	PROTECT(s = allocSExp(ENVSXP));
	SET_HASHTAB(s, CAR(args));
	setAttrib(s, R_ClassSymbol, getAttrib(HASHTAB(s), R_ClassSymbol));
    }

    setAttrib(s, R_NameSymbol, name);
    for (t = R_GlobalEnv; ENCLOS(t) != R_BaseEnv && pos > 2; t = ENCLOS(t))
	pos--;

    /* Finish the parent link before publishing the new search path. */
    SET_ENCLOS(s, ENCLOS(t));
    SET_ENCLOS(t, s);

    if(!isSpecial) { /* Temporary: need to remove the elements identified by objects(CAR(args)) */
#ifdef USE_GLOBAL_CACHE
	R_FlushGlobalCacheFromTable(HASHTAB(s));
	MARK_AS_GLOBAL_FRAME(s);
#endif
    } else {
#ifdef USE_GLOBAL_CACHE
	R_FlushGlobalCacheFromUserTable(HASHTAB(s));
	MARK_AS_GLOBAL_FRAME(s);
#endif
    }

    UNPROTECT(1); /* s */
    return s;
}



/*----------------------------------------------------------------------

  do_detach

  detach the specified environment.  Detachment only takes place by
  position.

*/

attribute_hidden SEXP do_detach(SEXP call, SEXP op, SEXP args, SEXP env)
{
    SEXP s, t, x;
    int pos, n;
    Rboolean isSpecial = FALSE;

    checkArity(op, args);
    pos = asInteger(CAR(args));

    for (n = 2, t = ENCLOS(R_GlobalEnv); t != R_BaseEnv; t = ENCLOS(t))
	n++;

    if (pos == n) /* n is the length of the search list */
	error(_("detaching \"package:base\" is not allowed"));

    for (t = R_GlobalEnv ; ENCLOS(t) != R_BaseEnv && pos > 2 ; t = ENCLOS(t))
	pos--;
    if (pos != 2) {
	error(_("invalid '%s' argument"), "pos");
	s = t;	/* for -Wall */
    }
    else {
	PROTECT(s = ENCLOS(t));
	x = ENCLOS(s);
	SET_ENCLOS(t, x);
	isSpecial = IS_USER_DATABASE(s);
	if(isSpecial) {
	    R_ObjectTable *tb = (R_ObjectTable*) R_ExternalPtrAddr(HASHTAB(s));
	    if(tb->onDetach) thread_udb_onDetach(tb->onDetach, tb);
	}

	SET_ENCLOS(s, R_BaseEnv);
    }
#ifdef USE_GLOBAL_CACHE
    if(!isSpecial) {
	R_FlushGlobalCacheFromTable(HASHTAB(s));
	MARK_AS_LOCAL_FRAME(s);
    } else {
	R_FlushGlobalCacheFromUserTable(HASHTAB(s));
	MARK_AS_LOCAL_FRAME(s); /* was _GLOBAL_ prior to 2.4.0 */
    }
#endif
    UNPROTECT(1);
    return s;
}



/*----------------------------------------------------------------------

  do_search

  Print out the current search path.

*/

attribute_hidden SEXP do_search(SEXP call, SEXP op, SEXP args, SEXP env)
{
    SEXP ans, name, t;
    int i, n;

    checkArity(op, args);
    n = 2;
    for (t = ENCLOS(R_GlobalEnv); t != R_BaseEnv ; t = ENCLOS(t))
	n++;
    PROTECT(ans = allocVector(STRSXP, n));
    /* TODO - what should the name of this be? */
    SET_STRING_ELT(ans, 0, mkChar(".GlobalEnv"));
    SET_STRING_ELT(ans, n-1, mkChar("package:base"));
    i = 1;
    for (t = ENCLOS(R_GlobalEnv); t != R_BaseEnv ; t = ENCLOS(t)) {
	name = getAttrib(t, R_NameSymbol);
	if (!isString(name) || length(name) < 1)
	    SET_STRING_ELT(ans, i, mkChar("(unknown)"));
	else
	    SET_STRING_ELT(ans, i, STRING_ELT(name, 0));
	i++;
    }
    UNPROTECT(1);
    return ans;
}


/*----------------------------------------------------------------------

  do_ls

  This code implements the functionality of the "ls" and "objects"
  functions.  [ ls(envir, all.names, sorted) ]

*/
#define NONEMPTY_(_FRAME_) \
    CHAR(PRINTNAME(TAG(_FRAME_)))[0] != '.'

static int FrameSize(SEXP frame, int all)
{
    int count = 0;
    if (all) {
	while (frame != R_NilValue) {
	    count += 1;
	    frame = CDR(frame);
	}
    } else {
	while (frame != R_NilValue) {
	    if (NONEMPTY_(frame))
		count += 1;
	    frame = CDR(frame);
	}
    }
    return count;
}

static void FrameNames(SEXP frame, int all, SEXP names, int *indx)
{
    if (all) {
	while (frame != R_NilValue) {
	    SET_STRING_ELT(names, *indx, PRINTNAME(TAG(frame)));
	    (*indx)++;
	    frame = CDR(frame);
	}
    } else {
	while (frame != R_NilValue) {
	    if (NONEMPTY_(frame)) {
		SET_STRING_ELT(names, *indx, PRINTNAME(TAG(frame)));
		(*indx)++;
	    }
	    frame = CDR(frame);
	}
    }
}

static void FrameValues(SEXP frame, int all, SEXP values, int *indx)
{
    if (all) {
	while (frame != R_NilValue) {
#         define DO_FrameValues						\
	    SEXP value = BINDING_VALUE(frame);				\
	    if (TYPEOF(value) == PROMSXP) {				\
		PROTECT(value);						\
		value = eval(value, R_GlobalEnv);			\
		UNPROTECT(1);						\
	    }								\
	    SET_VECTOR_ELT(values, *indx, lazy_duplicate(value));	\
	    (*indx)++

	    DO_FrameValues;
	    frame = CDR(frame);
	}
    } else {
	while (frame != R_NilValue) {
	    if (NONEMPTY_(frame)) {
		DO_FrameValues;
	    }
	    frame = CDR(frame);
	}
    }
}
#undef DO_FrameValues
#undef NONEMPTY_

#define CHECK_HASH_TABLE(table) do {		\
	if (TYPEOF(table) != VECSXP)		\
	    error("bad hash table contents");	\
    } while (0)

static int HashTableSize(SEXP table, int all)
{
    CHECK_HASH_TABLE(table);
    int count = 0;
    int n = length(table);
    int i;
    for (i = 0; i < n; i++)
	count += FrameSize(VECTOR_ELT(table, i), all);
    return count;
}

static void HashTableNames(SEXP table, int all, SEXP names, int *indx)
{
    CHECK_HASH_TABLE(table);
    int n = length(table);
    int i;
    for (i = 0; i < n; i++)
	FrameNames(VECTOR_ELT(table, i), all, names, indx);
}

static void HashTableValues(SEXP table, int all, SEXP values, int *indx)
{
    CHECK_HASH_TABLE(table);
    int n = length(table);
    int i;
    for (i = 0; i < n; i++)
	FrameValues(VECTOR_ELT(table, i), all, values, indx);
}

static int BuiltinSize(int all, int intern)
{
    int count = 0;
    SEXP s;
    int j;
    for (j = 0; j < HSIZE; j++) {
	for (s = R_intern_head(&R_SymbolTable[j]); s != R_NilValue; s = CDR(s)) {
	    if (intern) {
		if (INTERNAL(CAR(s)) != R_NilValue)
		    count++;
	    }
	    else {
		if ((all || CHAR(PRINTNAME(CAR(s)))[0] != '.')
		    && SYMVALUE(CAR(s)) != R_UnboundValue)
		    count++;
	    }
	}
    }
    return count;
}

static void
BuiltinNames(int all, int intern, SEXP names, int *indx)
{
    SEXP s;
    int j;
    for (j = 0; j < HSIZE; j++) {
	for (s = R_intern_head(&R_SymbolTable[j]); s != R_NilValue; s = CDR(s)) {
	    if (intern) {
		if (INTERNAL(CAR(s)) != R_NilValue)
		    SET_STRING_ELT(names, (*indx)++, PRINTNAME(CAR(s)));
	    }
	    else {
		if ((all || CHAR(PRINTNAME(CAR(s)))[0] != '.')
		    && SYMVALUE(CAR(s)) != R_UnboundValue)
		    SET_STRING_ELT(names, (*indx)++, PRINTNAME(CAR(s)));
	    }
	}
    }
}

static void
BuiltinValues(int all, int intern, SEXP values, int *indx)
{
    SEXP s, vl;
    int j;
    for (j = 0; j < HSIZE; j++) {
	for (s = R_intern_head(&R_SymbolTable[j]); s != R_NilValue; s = CDR(s)) {
	    if (intern) {
		if (INTERNAL(CAR(s)) != R_NilValue) {
		    vl = SYMVALUE(CAR(s));
		    if (TYPEOF(vl) == PROMSXP) {
			PROTECT(vl);
			vl = eval(vl, R_BaseEnv);
			UNPROTECT(1);
		    }
		    SET_VECTOR_ELT(values, (*indx)++, lazy_duplicate(vl));
		}
	    }
	    else {
		if ((all || CHAR(PRINTNAME(CAR(s)))[0] != '.')
		    && SYMVALUE(CAR(s)) != R_UnboundValue) {
		    vl = SYMVALUE(CAR(s));
		    if (TYPEOF(vl) == PROMSXP) {
			PROTECT(vl);
			vl = eval(vl, R_BaseEnv);
			UNPROTECT(1);
		    }
		    SET_VECTOR_ELT(values, (*indx)++, lazy_duplicate(vl));
		}
	    }
	}
    }
}

// .Internal(ls(envir, all.names, sorted)) :
attribute_hidden SEXP do_ls(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);

    SEXP env = CAR(args);

    /* if (env == R_BaseNamespace) env = R_BaseEnv; */

    int all = asLogical(CADR(args));
    if (all == NA_LOGICAL) all = 0;

    int sort_nms = asLogical(CADDR(args)); /* sorted = TRUE/FALSE */
    if (sort_nms == NA_LOGICAL) sort_nms = 0;

    return R_lsInternal3(env, (Rboolean) all, (Rboolean) sort_nms);
}

static int frame_size(SEXP env, int all)
{
    if (env == R_BaseEnv || env == R_BaseNamespace) return BuiltinSize(all, 0);
    if (HASHTAB(env) != R_NilValue) return HashTableSize(HASHTAB(env), all);
    return FrameSize(FRAME(env), all);
}

static void frame_names(SEXP env, int all, SEXP names)
{
    int k = 0;
    if (env == R_BaseEnv || env == R_BaseNamespace)
        BuiltinNames(all, 0, names, &k);
    else if (HASHTAB(env) != R_NilValue)
        HashTableNames(HASHTAB(env), all, names, &k);
    else
        FrameNames(FRAME(env), all, names, &k);
}

/* takes an environment, a boolean indicating whether to get all
   names and a boolean if sorted is desired */
// In Rinternals.h
SEXP R_lsInternal3(SEXP env, Rboolean all, Rboolean sorted)
{
#ifdef R_LIVE_RUNTIME
    if (R_borrowed(env)) {
        if (TYPEOF(env) != ENVSXP)
            R_live_fail("unsupported shared frame enumeration");
        SEXP ans = PROTECT(R_live_lookup(env, all ? R_TrueValue : R_FalseValue,
                                         LIVE_FRAME_NAMES));
        if (sorted) sortVector(ans, FALSE);
        UNPROTECT(1);
        return ans;
    }
#endif
    if(IS_USER_DATABASE(env)) {
	R_ObjectTable *tb = (R_ObjectTable*)
	    R_ExternalPtrAddr(HASHTAB(env));
	return(thread_udb_objects(tb->objects, tb));
    }

    /* Step 1 : Compute the Vector Size */
    if (!isEnvironment(env) && !isEnvironment(env = simple_as_environment(env)))
	error(_("invalid '%s' argument"), "envir");
    int k = frame_size(env, all);

    /* Step 2 : Allocate and Fill the Result */
    SEXP ans = PROTECT(allocVector(STRSXP, k));
    frame_names(env, all, ans);

    if(sorted) sortVector(ans, FALSE);
    UNPROTECT(1);
    return ans;
}

/* non-API version used in several packages */
// in Rinternals.h
SEXP R_lsInternal(SEXP env, Rboolean all)
{
    return R_lsInternal3(env, all, TRUE);
}

SEXP R_envSymbols(SEXP env)
{
    // this could be rewritten to avoid allocating the intermediate STRSXP
    // this would be mor efficient for non-USER-DATABASE environments
    SEXP names = PROTECT(R_lsInternal3(env, TRUE, FALSE));
    R_xlen_t n = XLENGTH(names);
    SEXP val = PROTECT(allocVector(VECSXP, n));
    for (R_xlen_t i = 0; i < n; i++)
	SET_VECTOR_ELT(val, i, installChar(STRING_ELT(names, i)));
    UNPROTECT(2); // names, val
    return val;			 
}

/* A shared frame can change between requests. Ask the session to
   resolve each of its bindings by name under the usual lookup rules. */
static SEXP environmentValues(SEXP env, int all, SEXP names)
{
#ifdef R_LIVE_RUNTIME
    if (R_borrowed(env)) {
	SEXP shared = R_live_lookup(env, names, LIVE_FRAME_VALUES);
	if (shared) {
	    PROTECT(shared);
	    SEXP values = shallow_duplicate(shared);
	    UNPROTECT(1);
	    return values;
	}
	/* A promise requires ordinary evaluation. Use the keys we already
	   enumerated, even if a force changes the shape of the frame. */
	SEXP values = PROTECT(allocVector(VECSXP, LENGTH(names)));
	for (int i = 0; i < LENGTH(names); i++) {
	    SEXP key = installTrChar(STRING_ELT(names, i));
	    SET_VECTOR_ELT(values, i, lazy_duplicate(R_getVar(key, env, FALSE)));
	}
	UNPROTECT(1);
	return values;
    }
#endif
    int n;
    if (names != R_NilValue)
	n = LENGTH(names);
    else if (env == R_BaseEnv || env == R_BaseNamespace)
	n = BuiltinSize(all, 0);
    else if (HASHTAB(env) != R_NilValue)
	n = HashTableSize(HASHTAB(env), all);
    else
	n = FrameSize(FRAME(env), all);

    SEXP values = PROTECT(allocVector(VECSXP, n));
    int k = 0;
    if (env == R_BaseEnv || env == R_BaseNamespace)
	BuiltinValues(all, 0, values, &k);
    else if (HASHTAB(env) != R_NilValue)
	HashTableValues(HASHTAB(env), all, values, &k);
    else
	FrameValues(FRAME(env), all, values, &k);
    UNPROTECT(1);
    return values;
}

/* transform an environment into a named list: as.list.environment(.) */

attribute_hidden SEXP do_env2list(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP env, ans, names;
    int k, all;

    checkArity(op, args);

    env = CAR(args);
    if (ISNULL(env))
	error(_("use of NULL environment is defunct"));
    if( !isEnvironment(env) ) {
	SEXP xdata;
	if( IS_S4_OBJECT(env) && TYPEOF(env) == OBJSXP &&
	    (xdata = R_getS4DataSlot(env, ENVSXP)) != R_NilValue)
	    env = xdata;
	else
	    error(_("argument must be an environment"));
    }

    all = asLogical(CADR(args)); /* all.names = TRUE/FALSE */
    if (all == NA_LOGICAL) all = 0;

    int sort_nms = asLogical(CADDR(args)); /* sorted = TRUE/FALSE */
    if (sort_nms == NA_LOGICAL) sort_nms = 0;

    PROTECT(names = R_lsInternal3(env, all, FALSE));
    PROTECT(ans = environmentValues(env, all, names));
    k = LENGTH(names);

    if(k == 0) { // no sorting, keep NULL names
	UNPROTECT(2);
	return(ans);
    }
    if(sort_nms) {
	// return list with *sorted* names
	SEXP sind = PROTECT(allocVector(INTSXP, k));
	int *indx = INTEGER(sind);
	for (int i = 0; i < k; i++) indx[i] = i;
	orderVector1(indx, k, names, /* nalast */ true, /* decreasing */ false,
		     R_NilValue);
	SEXP ans2   = PROTECT(allocVector(VECSXP, k));
	SEXP names2 = PROTECT(allocVector(STRSXP, k));
	for(int i = 0; i < k; i++) {
	    SET_STRING_ELT(names2, i, STRING_ELT(names, indx[i]));
	    SET_VECTOR_ELT(ans2,   i, VECTOR_ELT(ans,   indx[i]));
	}
	setAttrib(ans2, R_NamesSymbol, names2);
	UNPROTECT(5);
	return(ans2);
    }
    else {
	setAttrib(ans, R_NamesSymbol, names);
	UNPROTECT(2);
	return(ans);
    }
}

/*
 * apply a function to all objects in an environment and return the
 * results in a list.
 * Equivalent to lapply(as.list(env, all.names=all.names), FUN, ...)
 */
/* This is a special .Internal */
attribute_hidden SEXP do_eapply(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP env, ans, R_fcall, FUN, tmp, tmp2, ind;
    int i;
    int /* boolean */ all, useNms;

    checkArity(op, args);

    PROTECT(env = eval(CAR(args), rho));
    if (ISNULL(env))
	error(_("use of NULL environment is defunct"));
    if( !isEnvironment(env) )
	error(_("argument must be an environment"));

    FUN = CADR(args);
    if (!isSymbol(FUN))
	error(_("arguments must be symbolic"));

    /* 'all.names' : */
    all = asLogical(PROTECT(eval(CADDR(args), rho)));
    UNPROTECT(1);
    if (all == NA_LOGICAL) all = 0;

    /* 'USE.NAMES' : */
    useNms = asLogical(PROTECT(eval(CADDDR(args), rho)));
    UNPROTECT(1);
    if (useNms == NA_LOGICAL) useNms = 0;

    /* FUN may change the environment after we have read its values. */
    bool needNames = useNms;
#ifdef R_LIVE_RUNTIME
    needNames = needNames || R_borrowed(env);
#endif
    SEXP names = PROTECT(needNames ? R_lsInternal3(env, all, FALSE) : R_NilValue);
    PROTECT(tmp2 = environmentValues(env, all, names));
    int n = LENGTH(tmp2);
    PROTECT(ans = allocVector(VECSXP, n));

    SEXP Xsym = R_ApplyInputSymbol;
    SEXP isym = R_ApplyIndexSymbol;
    PROTECT_INDEX pidx;
    PROTECT_WITH_INDEX(ind = R_NilValue, &pidx);
    /* tmp :=  `[`(<elist>, i) */
    PROTECT(tmp = LCONS(R_Bracket2Symbol,
			LCONS(Xsym, LCONS(isym, R_NilValue))));
    /* fcall :=  <FUN>( tmp, ... ) */
    PROTECT(R_fcall = LCONS(FUN, LCONS(tmp, LCONS(R_DotsSymbol, R_NilValue))));

    defineVar(Xsym, tmp2, rho);
    INCREMENT_NAMED(tmp2);

    for(i = 0; i < n; i++) {
	/* FUN may have retained the previous subscript. */
	if (!i || MAYBE_SHARED(ind)) {
	    REPROTECT(ind = ScalarInteger(i + 1), pidx);
	    defineVar(isym, ind, rho);
	    INCREMENT_NAMED(ind);
	} else INTEGER(ind)[0] = i + 1;
	SEXP tmp = R_forceAndCall(R_fcall, 1, rho);
	if (MAYBE_REFERENCED(tmp))
	    tmp = lazy_duplicate(tmp);
	SET_VECTOR_ELT(ans, i, tmp);
    }

    if (useNms) setAttrib(ans, R_NamesSymbol, names);
    UNPROTECT(7);
    return(ans);
}

/* Count under the same read permission as binding lookup. Pass the
   count back directly without allocating a session scalar. */
#ifdef R_LIVE_RUNTIME
#define SHARED_FRAME_SIZE(rho, type) do { \
    if (R_borrowed(rho)) { \
        R_live_lookup(rho, R_NilValue, LIVE_FRAME_SIZE); \
        return (type) R_live->job->length; \
    } \
} while (0)
#else
#define SHARED_FRAME_SIZE(rho, type) ((void)0)
#endif

/* Leaks out via inlining in ../library/tools/src/ */
#define R_ENVLENGTH(NAME_, LENGTH_FN_, TYPE_)				\
TYPE_ NAME_(SEXP rho)							\
{									\
    SHARED_FRAME_SIZE(rho, TYPE_);					\
    if(IS_USER_DATABASE(rho)) {						\
	R_ObjectTable *tb = (R_ObjectTable*) R_ExternalPtrAddr(HASHTAB(rho)); \
	return LENGTH_FN_(thread_udb_objects(tb->objects, tb));				\
    } else return frame_size(rho, 1);				\
}

R_ENVLENGTH(Rf_envlength,   length, int)

R_ENVLENGTH(Rf_envxlength, xlength, R_xlen_t)

/*----------------------------------------------------------------------

  do_builtins

  Return the names of all the built in functions.  These are fetched
  directly from the symbol table.

*/

attribute_hidden SEXP do_builtins(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP ans;
    int intern, nelts;
    checkArity(op, args);
    intern = asLogical(CAR(args));
    if (intern == NA_INTEGER) intern = 0;
    nelts = BuiltinSize(1, intern);
    PROTECT(ans = allocVector(STRSXP, nelts));
    nelts = 0;
    BuiltinNames(1, intern, ans, &nelts);
    sortVector(ans, TRUE);
    UNPROTECT(1); /* ans */
    return ans;
}


/*----------------------------------------------------------------------

  do_pos2env

  This function returns the environment at a specified position in the
  search path or the environment of the caller of
  pos.to.env (? but pos.to.env is usually used in arg lists and hence
  is evaluated in the calling environment so this is one higher).

  When pos = -1 the environment of the closure that pos2env is
  evaluated in is obtained. Note: this relies on pos.to.env being
  a primitive.

 */
static SEXP pos2env(int pos, SEXP call)
{
    SEXP env;
    RCNTXT *cptr;

    if (pos == NA_INTEGER || pos < -1 || pos == 0) {
	errorcall(call, _("invalid '%s' argument"), "pos");
	env = call;/* just for -Wall */
    }
    else if (pos == -1) {
	/* make sure the context is a funcall */
	cptr = R_GlobalContext;
	while( !(cptr->callflag & CTXT_FUNCTION) && cptr->nextcontext
	       != NULL )
	    cptr = cptr->nextcontext;
	if( !(cptr->callflag & CTXT_FUNCTION) )
	    errorcall(call, _("no enclosing environment"));

	env = cptr->sysparent;
	if (R_GlobalEnv != R_NilValue && env == R_NilValue)
	    errorcall(call, _("invalid '%s' argument"), "pos");
    }
    else {
	for (env = R_GlobalEnv; env != R_EmptyEnv && pos > 1;
	     env = R_ParentEnv(env))
	    pos--;
	if (pos != 1)
	    errorcall(call, _("invalid '%s' argument"), "pos");
    }
    return env;
}

/* this is primitive */
attribute_hidden SEXP do_pos2env(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP env, pos;
    int i, npos;
    checkArity(op, args);
    check1arg(args, call, "x");

    PROTECT(pos = coerceVector(CAR(args), INTSXP));
    npos = length(pos);
    if (npos <= 0)
	errorcall(call, _("invalid '%s' argument"), "pos");
    if (npos == 1)
	env = pos2env(INTEGER(pos)[0], call);
    else {
	PROTECT(env = allocVector(VECSXP, npos));
	for (i = 0; i < npos; i++) {
	    SET_VECTOR_ELT(env, i, pos2env(INTEGER(pos)[i], call));
	}
	UNPROTECT(1); /* env */
    }
    UNPROTECT(1); /* pos */
    return env;
}

static SEXP matchEnvir(SEXP call, const char *what)
{
    SEXP t, name;
    const void *vmax = vmaxget();
    if(!strcmp(".GlobalEnv", what))
	return R_GlobalEnv;
    if(!strcmp("package:base", what))
	return R_BaseEnv;
    for (t = R_ParentEnv(R_GlobalEnv); t != R_EmptyEnv ; t = R_ParentEnv(t)) {
	name = getAttrib(t, R_NameSymbol);
	if(isString(name) && length(name) > 0 &&
	   !strcmp(translateChar(STRING_ELT(name, 0)), what)) {
	    vmaxset(vmax);
	    return t;
	}
    }
    errorcall(call, _("no item called \"%s\" on the search list"), what);
    /* not reached */
    vmaxset(vmax);
    return R_NilValue;
}

/* This is primitive */
attribute_hidden SEXP
do_as_environment(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP arg = CAR(args), ans;
    checkArity(op, args);
    check1arg(args, call, "x");
    if(isEnvironment(arg))
	return arg;
    /* DispatchOrEval internal generic: as.environment */
    if(isObject(arg) &&
       DispatchOrEval(call, op, "as.environment", args, rho, &ans, 0, 1))
	return ans;
    switch(TYPEOF(arg)) {
    case STRSXP:
	return matchEnvir(call, translateChar(asChar(arg)));
    case REALSXP:
    case INTSXP:
	return do_pos2env(call, op, args, rho);
    case NILSXP:
	errorcall(call,_("using 'as.environment(NULL)' is defunct"));
	return R_BaseEnv;	/* -Wall */
    case OBJSXP: {
	/* dispatch was tried above already */
	SEXP dot_xData = R_getS4DataSlot(arg, ENVSXP);
	if(!isEnvironment(dot_xData))
	    errorcall(call, _("S4 object does not extend class \"environment\""));
	else
	    return(dot_xData);
    }
    case VECSXP: {
	/* implement as.environment.list() {isObject(.) is false for a list} */
	SEXP call, val;
	PROTECT(call = lang4(install("list2env"), arg,
			     /* envir = */R_NilValue,
			     /* parent = */R_EmptyEnv));
	val = eval(call, rho);
	UNPROTECT(1);
	return val;
    }
    default:
	errorcall(call, _("invalid object for 'as.environment'"));
	return R_NilValue;	/* -Wall */
    }
}

void R_LockEnvironment(SEXP env, Rboolean bindings)
{
    if(IS_S4_OBJECT(env) && (TYPEOF(env) == OBJSXP))
	env = R_getS4DataSlot(env, ANYSXP); /* better be an ENVSXP */
    require_local_frame(env);
    if (env == R_BaseEnv || env == R_BaseNamespace) {
	if (bindings) {
#ifdef R_LIVE_RUNTIME
            int startup = env == R_BaseNamespace && !FRAME_IS_LOCKED(env);
#endif
	    SEXP s;
	    int j;
	    for (j = 0; j < HSIZE; j++)
		for (s = R_SymbolTable[j]; s != R_NilValue; s = CDR(s))
		    if(SYMVALUE(CAR(s)) != R_UnboundValue) {
#ifdef R_LIVE_RUNTIME
                        SEXP p = SYMVALUE(CAR(s));
                        if (startup && TYPEOF(p) == PROMSXP && !PROMISE_IS_EVALUATED(p))
                            SETLEVELS(p, PROMISE_LOADER_MASK);
#endif
			LOCK_BINDING(CAR(s));
                    }
	}
	LOCK_FRAME(env);
	return;
    }

    if (TYPEOF(env) != ENVSXP)
	error(_("not an environment"));
    if (bindings) {
	if (IS_HASHED(env)) {
	    SEXP table, chain;
	    int i, size;
	    table = HASHTAB(env);
	    size = HASHSIZE(table);
	    for (i = 0; i < size; i++)
		for (chain = VECTOR_ELT(table, i);
		     chain != R_NilValue;
		     chain = CDR(chain))
		    LOCK_BINDING(chain);
	}
	else {
	    SEXP frame;
	    for (frame = FRAME(env); frame != R_NilValue; frame = CDR(frame))
		LOCK_BINDING(frame);
	}
    }
    LOCK_FRAME(env);
}

Rboolean R_EnvironmentIsLocked(SEXP env)
{
    if (TYPEOF(env) == NILSXP)
	error(_("use of NULL environment is defunct"));
    if (TYPEOF(env) != ENVSXP &&
	TYPEOF((env = simple_as_environment(env))) != ENVSXP)
	error(_("not an environment"));
#ifdef R_LIVE_RUNTIME
    if (R_borrowed(env))
        return R_live_lookup(env, R_NilValue, LIVE_ENV_LOCKED) == R_TrueValue;
#endif
    return FRAME_IS_LOCKED(env) != 0;
}

attribute_hidden SEXP do_lockEnv(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP frame;
    Rboolean bindings;
    checkArity(op, args);
    frame = CAR(args);
    bindings = asRbool(CADR(args), call);
    R_LockEnvironment(frame, bindings);
    return R_NilValue;
}

attribute_hidden SEXP do_envIsLocked(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    return ScalarLogical(R_EnvironmentIsLocked(CAR(args)));
}

void R_LockBinding(SEXP sym, SEXP env)
{
    if (TYPEOF(sym) != SYMSXP)
	error(_("not a symbol"));
    if (TYPEOF(env) == NILSXP)
	error(_("use of NULL environment is defunct"));
    if (TYPEOF(env) != ENVSXP &&
	TYPEOF((env = simple_as_environment(env))) != ENVSXP)
	error(_("not an environment"));
    require_local_frame(env);
    if (env == R_BaseEnv || env == R_BaseNamespace)
	/* It is a symbol, so must have a binding even if it is
	   R_UnboundSymbol */
	LOCK_BINDING(sym);
    else {
	SEXP binding = findVarLocInFrame(env, sym, NULL);
	if (binding == R_NilValue)
	    error(_("no binding for \"%s\""), EncodeChar(PRINTNAME(sym)));
	LOCK_BINDING(binding);
    }
}

void R_unLockBinding(SEXP sym, SEXP env)
{
    if (TYPEOF(sym) != SYMSXP)
	error(_("not a symbol"));
    if (TYPEOF(env) == NILSXP)
	error(_("use of NULL environment is defunct"));
    if (TYPEOF(env) != ENVSXP &&
	TYPEOF((env = simple_as_environment(env))) != ENVSXP)
	error(_("not an environment"));
    require_local_frame(env);
    if (env == R_BaseEnv || env == R_BaseNamespace)
	/* It is a symbol, so must have a binding even if it is
	   R_UnboundSymbol */
	UNLOCK_BINDING(sym);
    else {
	SEXP binding = findVarLocInFrame(env, sym, NULL);
	if (binding == R_NilValue)
	    error(_("no binding for \"%s\""), EncodeChar(PRINTNAME(sym)));
	UNLOCK_BINDING(binding);
    }
}

void R_MakeDelayedBinding(SEXP sym, SEXP expr, SEXP evalEnv, SEXP env) {
    if (TYPEOF(sym) != SYMSXP)
	error(_("not a symbol"));
    if (TYPEOF(env) != ENVSXP)
	error(_("not an environment"));
    if (TYPEOF(evalEnv) != ENVSXP)
	error(_("not an environment"));
    defineVar(sym, Rf_mkPROMISE(expr, evalEnv), env);
}

void R_MakeForcedBinding(SEXP sym, SEXP expr, SEXP value, SEXP env) {
    if (TYPEOF(sym) != SYMSXP)
	error(_("not a symbol"));
    if (TYPEOF(env) != ENVSXP)
	error(_("not an environment"));
    defineVar(sym, R_mkEVPROMISE(expr, value), env);
}

void R_MakeMissingBinding(SEXP sym, SEXP env) {
    if (TYPEOF(sym) != SYMSXP)
	error(_("not a symbol"));
    if (TYPEOF(env) != ENVSXP)
	error(_("not an environment"));
    defineVar(sym, R_MissingArg, env);
}

void R_MakeActiveBinding(SEXP sym, SEXP fun, SEXP env)
{
    if (TYPEOF(sym) != SYMSXP)
	error(_("not a symbol"));
    if (! isFunction(fun))
	error(_("not a function"));
    if (TYPEOF(env) == NILSXP)
	error(_("use of NULL environment is defunct"));
    if (TYPEOF(env) != ENVSXP &&
	TYPEOF((env = simple_as_environment(env))) != ENVSXP)
	error(_("not an environment"));
    require_local_frame(env);
    bool outer = R_begin_table_update();
    if (env == R_BaseEnv || env == R_BaseNamespace) {
	if (SYMVALUE(sym) != R_UnboundValue && ! IS_ACTIVE_BINDING(sym))
	    error(_("symbol already has a regular binding"));
	else if (BINDING_IS_LOCKED(sym))
	    error(_("cannot change active binding if binding is locked"));
	SET_SYMVALUE(sym, fun);
	SET_ACTIVE_BINDING_BIT(sym);
	/* we don't need to worry about the global cache here as
	   a regular binding cannot be changed */
    }
    else {
	SEXP binding = findVarLocInFrame(env, sym, NULL);
	if (binding == R_NilValue) {
	    defineVar(sym, fun, env); /* fails if env is locked */
	    binding = findVarLocInFrame(env, sym, NULL);
	    SET_ACTIVE_BINDING_BIT(binding);
	}
	else if (! IS_ACTIVE_BINDING(binding))
	    error(_("symbol already has a regular binding"));
	else if (BINDING_IS_LOCKED(binding))
	    error(_("cannot change active binding if binding is locked"));
	else
	    SETCAR(binding, fun);
    }
    R_end_table_update(outer);
}

#ifdef R_LIVE_RUNTIME
static Rboolean shared_binding_flag(SEXP sym, SEXP env, RLiveLookup mode)
{
    SEXP flag = R_live_lookup(env, sym, mode);
    if (flag == R_UnboundValue)
        error(_("no binding for \"%s\""), EncodeChar(PRINTNAME(sym)));
    return flag == R_TrueValue;
}
#endif

Rboolean R_BindingIsLocked(SEXP sym, SEXP env)
{
    if (TYPEOF(sym) != SYMSXP)
	error(_("not a symbol"));
    if (TYPEOF(env) == NILSXP)
	error(_("use of NULL environment is defunct"));
    if (TYPEOF(env) != ENVSXP &&
	TYPEOF((env = simple_as_environment(env))) != ENVSXP)
	error(_("not an environment"));
#ifdef R_LIVE_RUNTIME
    if (R_borrowed(env)) return shared_binding_flag(sym, env, LIVE_BINDING_LOCKED);
#endif
    if (env == R_BaseEnv || env == R_BaseNamespace)
	/* It is a symbol, so must have a binding even if it is
	   R_UnboundSymbol */
	return BINDING_IS_LOCKED(sym) != 0;
    else {
	SEXP binding = findVarLocInFrame(env, sym, NULL);
	if (binding == R_NilValue)
	    error(_("no binding for \"%s\""), EncodeChar(PRINTNAME(sym)));
	return BINDING_IS_LOCKED(binding) != 0;
    }
}

Rboolean R_BindingIsActive(SEXP sym, SEXP env)
{
    if (TYPEOF(sym) != SYMSXP)
	error(_("not a symbol"));
    if (TYPEOF(env) == NILSXP)
	error(_("use of NULL environment is defunct"));
    if (TYPEOF(env) != ENVSXP &&
	TYPEOF((env = simple_as_environment(env))) != ENVSXP)
	error(_("not an environment"));
#ifdef R_LIVE_RUNTIME
    if (R_borrowed(env)) return shared_binding_flag(sym, env, LIVE_BINDING_ACTIVE);
#endif
    if (env == R_BaseEnv || env == R_BaseNamespace)
	/* It is a symbol, so must have a binding even if it is
	   R_UnboundSymbol */
	return IS_ACTIVE_BINDING(sym) != 0;
    else {
	SEXP binding = findVarLocInFrame(env, sym, NULL);
	if (binding == R_NilValue)
	    error(_("no binding for \"%s\""), EncodeChar(PRINTNAME(sym)));
	return IS_ACTIVE_BINDING(binding) != 0;
    }
}

attribute_hidden Rboolean R_HasFancyBindings(SEXP rho)
{
    if (IS_HASHED(rho)) {
	SEXP table, chain;
	int i, size;

	table = HASHTAB(rho);
	size = HASHSIZE(table);
	for (i = 0; i < size; i++)
	    for (chain = VECTOR_ELT(table, i);
		 chain != R_NilValue;
		 chain = CDR(chain))
		if (IS_ACTIVE_BINDING(chain) || BINDING_IS_LOCKED(chain))
		    return TRUE;
	return FALSE;
    }
    else {
	SEXP frame;

	for (frame = FRAME(rho); frame != R_NilValue; frame = CDR(frame))
	    if (IS_ACTIVE_BINDING(frame) || BINDING_IS_LOCKED(frame))
		return TRUE;
	return FALSE;
    }
}

SEXP R_DelayedBindingExpression(SEXP sym, SEXP env)
{
    R_BindingType_t type;
    SEXP expr = binding_info(sym, env, BIND_EXPR, &type);
    if (type != R_BindingTypeDelayed) error(_("not a delayed binding"));
    return expr;
}

SEXP R_ForcedBindingExpression(SEXP sym, SEXP env)
{
    R_BindingType_t type;
    SEXP expr = binding_info(sym, env, BIND_EXPR, &type);
    if (type != R_BindingTypeForced) error(_("not a forced binding"));
    return expr;
}

SEXP R_DelayedBindingEnvironment(SEXP sym, SEXP env)
{
    R_BindingType_t type;
    SEXP where = binding_info(sym, env, BIND_ENV, &type);
    if (type == R_BindingTypeUnbound) error(_("unbound variable"));
    if (type != R_BindingTypeDelayed) error(_("not a delayed binding"));
    return where;
}

SEXP R_ActiveBindingFunction(SEXP sym, SEXP env)
{
    if (TYPEOF(sym) != SYMSXP)
	error(_("not a symbol"));
    if (TYPEOF(env) == NILSXP)
	error(_("use of NULL environment is defunct"));
    if (TYPEOF(env) != ENVSXP &&
	TYPEOF((env = simple_as_environment(env))) != ENVSXP)
	error(_("not an environment"));
    R_BindingType_t type;
    SEXP fun = binding_info(sym, env, BIND_FUN, &type);
    if (type == R_BindingTypeUnbound)
        error(_("no binding for \"%s\""), EncodeChar(PRINTNAME(sym)));
    if (type != R_BindingTypeActive)
        error(_("no active binding for \"%s\""), EncodeChar(PRINTNAME(sym)));
    return fun;
}

attribute_hidden SEXP do_lockBnd(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP sym, env;
    checkArity(op, args);
    sym = CAR(args);
    env = CADR(args);
    switch(PRIMVAL(op)) {
    case 0:
	R_LockBinding(sym, env);
	break;
    case 1:
	R_unLockBinding(sym, env);
	break;
    default:
	error(_("unknown op"));
    }
    return R_NilValue;
}

attribute_hidden SEXP do_bndIsLocked(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP sym, env;
    checkArity(op, args);
    sym = CAR(args);
    env = CADR(args);
    return ScalarLogical(R_BindingIsLocked(sym, env));
}

attribute_hidden SEXP do_mkActiveBnd(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP sym, fun, env;
    checkArity(op, args);
    sym = CAR(args);
    fun = CADR(args);
    env = CADDR(args);
    R_MakeActiveBinding(sym, fun, env);
    return R_NilValue;
}

attribute_hidden SEXP do_bndIsActive(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP sym, env;
    checkArity(op, args);
    sym = CAR(args);
    env = CADR(args);
    return ScalarLogical(R_BindingIsActive(sym, env));
}

attribute_hidden SEXP do_activeBndFun(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP sym, env;
    checkArity(op, args);
    sym = CAR(args);
    env = CADR(args);
    return R_ActiveBindingFunction(sym, env);
}

/* This is a .Internal with no wrapper */
attribute_hidden SEXP do_mkUnbound(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP sym;
    checkArity(op, args);
    sym = CAR(args);

    if (TYPEOF(sym) != SYMSXP) error(_("not a symbol"));
    /* This is not quite the same as SET_SYMBOL_BINDING_VALUE as it
       does not allow active bindings to be unbound */
    if (FRAME_IS_LOCKED(R_BaseEnv))
	error(_("cannot remove bindings from a locked environment"));
    if (R_BindingIsLocked(sym, R_BaseEnv))
	error(_("cannot unbind a locked binding"));
    if (R_BindingIsActive(sym, R_BaseEnv))
	error(_("cannot unbind an active binding"));
    SET_SYMVALUE(sym, R_UnboundValue);
#ifdef USE_GLOBAL_CACHE
    R_FlushGlobalCache(sym);
#endif
    return R_NilValue;
}

/* C version of new.env */
SEXP R_NewEnv(SEXP enclos, int hash, int size)
{
    if (hash)
	return R_NewHashedEnv(enclos, size);
    else
	return NewEnvironment(R_NilValue, R_NilValue, enclos);
}

attribute_hidden void R_RestoreHashCount(SEXP rho)
{
    if (IS_HASHED(rho)) {
	SEXP table;
	int i, count, size;

	table = HASHTAB(rho);
	size = HASHSIZE(table);
	for (i = 0, count = 0; i < size; i++)
	    if (VECTOR_ELT(table, i) != R_NilValue)
		count++;
	SET_HASHPRI(table, count);
    }
}

Rboolean R_IsPackageEnv(SEXP rho)
{
    if (TYPEOF(rho) == ENVSXP) {
	SEXP name = getAttrib(rho, R_NameSymbol);
	char *packprefix = "package:";
	size_t pplen = strlen(packprefix);
	if(isString(name) && length(name) > 0 &&
	   ! strncmp(packprefix, CHAR(STRING_ELT(name, 0)), pplen)) /* ASCII */
	    return TRUE;
	else
	    return FALSE;
    }
    else
	return FALSE;
}

SEXP R_PackageEnvName(SEXP rho)
{
    if (TYPEOF(rho) == ENVSXP) {
	SEXP name = getAttrib(rho, R_NameSymbol);
	char *packprefix = "package:";
	size_t pplen = strlen(packprefix);
	if(isString(name) && length(name) > 0 &&
	   ! strncmp(packprefix, CHAR(STRING_ELT(name, 0)), pplen)) /* ASCII */
	    return name;
	else
	    return R_NilValue;
    }
    else
	return R_NilValue;
}

attribute_hidden SEXP R_FindPackageEnv(SEXP info)
{
    SEXP expr, val;
    PROTECT(info);
    SEXP s_findPackageEnv = install("findPackageEnv");
    PROTECT(expr = LCONS(s_findPackageEnv, LCONS(info, R_NilValue)));
    val = eval(expr, R_BaseEnv);
    UNPROTECT(2);
    return val;
}

Rboolean R_IsNamespaceEnv(SEXP rho)
{
    if (rho == R_BaseNamespace)
	return TRUE;
    else if (TYPEOF(rho) == ENVSXP) {
	SEXP info = R_findVarInFrame(rho, R_NamespaceEnvSymbol);
	if (info != R_UnboundValue && TYPEOF(info) == ENVSXP) {
	    PROTECT(info);
	    SEXP spec = R_findVarInFrame(info, install("spec"));
	    UNPROTECT(1);
	    if (spec != R_UnboundValue &&
		TYPEOF(spec) == STRSXP && LENGTH(spec) > 0)
		return TRUE;
	    else
		return FALSE;
	}
	else return FALSE;
    }
    else return FALSE;
}

attribute_hidden SEXP do_isNSEnv(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    return R_IsNamespaceEnv(CAR(args)) ? mkTrue() : mkFalse();
}

SEXP R_NamespaceEnvSpec(SEXP rho)
{
    /* The namespace spec is a character vector that specifies the
       namespace.  The first element is the namespace name.  The
       second element, if present, is the namespace version.  Further
       elements may be added later. */
    if (rho == R_BaseNamespace)
	return R_namespace_symbols.base_name;
    else if (TYPEOF(rho) == ENVSXP) {
	SEXP info = R_findVarInFrame(rho, R_NamespaceEnvSymbol);
	if (info != R_UnboundValue && TYPEOF(info) == ENVSXP) {
	    PROTECT(info);
	    SEXP spec = R_findVarInFrame(info, install("spec"));
	    UNPROTECT(1);
	    if (spec != R_UnboundValue &&
		TYPEOF(spec) == STRSXP && LENGTH(spec) > 0)
		return spec;
	    else
		return R_NilValue;
	}
	else return R_NilValue;
    }
    else return R_NilValue;
}

SEXP R_FindNamespace(SEXP info)
{
    SEXP expr, val;
    PROTECT(info);
    SEXP s_getNamespace = install("getNamespace");
    PROTECT(expr = LCONS(s_getNamespace, LCONS(info, R_NilValue)));
    val = eval(expr, R_BaseEnv);
    UNPROTECT(2);
    return val;
}

static SEXP checkNSname(SEXP call, SEXP name)
{
    switch (TYPEOF(name)) {
    case SYMSXP:
	break;
    case STRSXP:
	if (LENGTH(name) >= 1) {
	    name = installTrChar(STRING_ELT(name, 0));
	    break;
	}
	/* else fall through */
    default:
	errorcall(call, _("bad namespace name"));
    }
    return name;
}

// .Internal(registerNamespace(name, env))
attribute_hidden SEXP do_regNS(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP name, val;
    checkArity(op, args);
    name = checkNSname(call, CAR(args));
    val = CADR(args);
    if (R_findVarInFrame(R_NamespaceRegistry, name) != R_UnboundValue)
	errorcall(call, _("namespace already registered"));
    defineVar(name, val, R_NamespaceRegistry);
    return R_NilValue;
}

// .Internal(unregisterNamespace(nsname))
attribute_hidden SEXP do_unregNS(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP name;
    int hashcode;
    checkArity(op, args);
    name = checkNSname(call, CAR(args));
    if (R_findVarInFrame(R_NamespaceRegistry, name) == R_UnboundValue)
	errorcall(call, _("namespace not registered"));
    if( !HASHASH(PRINTNAME(name)))
	hashcode = R_Newhashpjw(CHAR(PRINTNAME(name)));
    else
	hashcode = HASHVALUE(PRINTNAME(name));
    RemoveVariable(name, hashcode, R_NamespaceRegistry);
    return R_NilValue;
}

// .Internal(getRegisteredNamespace(name))  ==  .getNamespace(name)
// .Internal(isRegisteredNamespace (name))  ==  isNamespaceLoaded(name)
attribute_hidden SEXP do_getRegNS(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    SEXP name, val;
    checkArity(op, args);
    if (R_running_worker()) name = checkNSname(call, CAR(args));
    else {
        name = checkNSname(call, PROTECT(coerceVector(CAR(args), SYMSXP)));
        UNPROTECT(1);
    }
    val = R_findVarInFrame(R_NamespaceRegistry, name);

    switch(PRIMVAL(op)) {
    case 0: // get..()
	if (val == R_UnboundValue)
	    return R_NilValue;
	else
	    return val;
    case 1: // is..()
	return ScalarLogical(val == R_UnboundValue ? FALSE : TRUE);

    default: error(_("unknown op"));
    }
    return R_NilValue; // -Wall
}

SEXP R_getRegisteredNamespace(const char *name)
{
    SEXP sym = install(name);
    SEXP val = R_findVarInFrame(R_NamespaceRegistry, sym);
    if (val == R_UnboundValue)
	return R_NilValue;
    else
	return val;
}

// .Internal(getNamespaceRegistry())
attribute_hidden SEXP do_getNSRegistry(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    return R_NamespaceRegistry;
}

static SEXP getVarValInFrame(SEXP rho, SEXP sym, int unbound_ok)
{
    SEXP val = R_findVarInFrame(rho, sym);
    if (! unbound_ok && val == R_UnboundValue)
	error(_("object '%s' not found"), EncodeChar(PRINTNAME(sym)));
    if (TYPEOF(val) == PROMSXP) {
	PROTECT(val);
	val = eval(val, R_EmptyEnv);
	UNPROTECT(1);
    }
    return val;
}

static SEXP checkVarName(SEXP call, SEXP name)
{
    switch(TYPEOF(name)) {
    case SYMSXP: break;
    case STRSXP:
	if (LENGTH(name) >= 1) {
	    name = installTrChar(STRING_ELT(name, 0));
	    break;
	}
	/* else fall through */
    default:
	errorcall(call, _("bad variable name"));
    }
    return name;
}

static SEXP callR1(SEXP fun, SEXP arg)
{
    SEXP R_xSymbol = R_namespace_symbols.x;
    SEXP rho = PROTECT(NewEnvironment(R_NilValue, R_NilValue, R_BaseNamespace));
    defineVar(R_xSymbol, arg, rho);
    SEXP expr = PROTECT(lang2(fun, R_xSymbol));
    SEXP val = eval(expr, rho);
    /**** ideally this should clear out rho if it isn't captured - LT */
    UNPROTECT(2); /* rho, expr */
    return val;
}

attribute_hidden SEXP R_getNSValue(SEXP call, SEXP ns, SEXP name, int exported)
{
    if (R_IsNamespaceEnv(ns))
	PROTECT(ns);
    else {
	SEXP pkg = checkNSname(call, ns);
	ns = R_findVarInFrame(R_NamespaceRegistry, pkg);
#ifdef R_LIVE_RUNTIME
        if (R_live && ns == R_UnboundValue && !R_live_on_host()) {
            ns = PROTECT(R_live_lookup(R_NamespaceRegistry, pkg, LIVE_NAMESPACE));
            if (inherits(ns, "error")) R_signalErrorCondition(ns, call);
            UNPROTECT(1);
        }
#endif
	if (ns == R_UnboundValue)
	    ns = callR1(R_namespace_symbols.load, pkg);
	PROTECT(ns);
	if (! R_IsNamespaceEnv(ns))
	    errorcall(call, _("bad namespace"));
    }

    name = checkVarName(call, name);

    SEXP val;

    /* base or non-exported variables */
    if (ns == R_BaseNamespace || ! exported) {
	val = getVarValInFrame(ns, name, FALSE);
	UNPROTECT(1); /* ns */
	return val;
    }

    /* exported variables */
    SEXP info = PROTECT(getVarValInFrame(ns, R_NamespaceEnvSymbol, FALSE));
    SEXP exports = PROTECT(getVarValInFrame(info, R_namespace_symbols.exports, FALSE));
    SEXP exportName = PROTECT(getVarValInFrame(exports, name, TRUE));
    if (exportName != R_UnboundValue) {
	val = eval(checkVarName(call, exportName), ns);
	UNPROTECT(4);  /* ns, info, exports, exportName */
	return val;
    }

    /* lazydata */
    SEXP ld = PROTECT(getVarValInFrame(info, R_namespace_symbols.lazydata, FALSE));
    val = getVarValInFrame(ld, name, TRUE);
    if (val != R_UnboundValue) {
	UNPROTECT(5); /* ns, info, exports, exportName, ld */
	return val;
    }

    SEXP nsname = PROTECT(callR1(R_namespace_symbols.get_name, ns));
    if (TYPEOF(nsname) != STRSXP || LENGTH(nsname) != 1)
	errorcall(call, "bad value returned by `getNamespaceName'");
    errorcall_cpy(call,
		  _("'%s' is not an exported object from 'namespace:%s'"),
		  EncodeChar(PRINTNAME(name)),
		  CHAR(STRING_ELT(nsname, 0)));
    return NULL; /* not reached */
}

attribute_hidden SEXP do_getNSValue(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    SEXP ns = CAR(args);
    SEXP name = CADR(args);
    int exported = asLogical(CADDR(args));

    return R_getNSValue(R_NilValue, ns, name, exported);
}

attribute_hidden
SEXP do_colon2(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    /* use R_NilValue for the call to avoid changing the error message */
    return R_getNSValue(R_NilValue, CAR(args), CADR(args), TRUE);
}

attribute_hidden
SEXP do_colon3(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    checkArity(op, args);
    return R_getNSValue(call, CAR(args), CADR(args), FALSE);
}

attribute_hidden SEXP do_importIntoEnv(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    /* This function copies values of variables from one environment
       to another environment, possibly with different names.
       Promises are not forced and active bindings are preserved. */
    SEXP impenv, impnames, expenv, expnames;
    SEXP impsym, expsym, val;
    int i, n;

    checkArity(op, args);

    impenv = CAR(args); args = CDR(args);
    impnames = CAR(args); args = CDR(args);
    expenv = CAR(args); args = CDR(args);
    expnames = CAR(args); args = CDR(args);

    if (TYPEOF(impenv) == NILSXP)
	error(_("use of NULL environment is defunct"));
    if (TYPEOF(impenv) != ENVSXP &&
	TYPEOF((impenv = simple_as_environment(impenv))) != ENVSXP)
	error(_("bad import environment argument"));
    if (TYPEOF(expenv) == NILSXP)
	error(_("use of NULL environment is defunct"));
    if (TYPEOF(expenv) != ENVSXP &&
	TYPEOF((expenv = simple_as_environment(expenv))) != ENVSXP)
	error(_("bad export environment argument"));
    if (TYPEOF(impnames) != STRSXP || TYPEOF(expnames) != STRSXP)
	error(_("invalid '%s' argument"), "names");
    if (LENGTH(impnames) != LENGTH(expnames))
	error(_("length of import and export names must match"));

    n = LENGTH(impnames);
    for (i = 0; i < n; i++) {
	impsym = installTrChar(STRING_ELT(impnames, i));
	expsym = installTrChar(STRING_ELT(expnames, i));

	/* find the binding--may be a CONS cell or a symbol */
	SEXP binding = R_NilValue;
	for (SEXP env = expenv;
	     env != R_EmptyEnv && binding == R_NilValue;
	     env = ENCLOS(env))
	    if (env == R_BaseNamespace) {
		if (SYMVALUE(expsym) != R_UnboundValue)
		    binding = expsym;
	    } else
		binding = findVarLocInFrame(env, expsym, NULL);
	if (binding == R_NilValue)
	    binding = expsym;

	/* get value of the binding; do not force promises */
	if (TYPEOF(binding) == SYMSXP) {
	    if (SYMVALUE(expsym) == R_UnboundValue)
		error(_("exported symbol '%s' has no value"),
		      CHAR(PRINTNAME(expsym)));
	    val = SYMVALUE(expsym);
	}
	else val = CAR(binding);

	/* import the binding */
	if (IS_ACTIVE_BINDING(binding))
	    R_MakeActiveBinding(impsym, val, impenv);
	/* This is just a tiny optimization */
	else if (impenv == R_BaseNamespace || impenv == R_BaseEnv)
	    gsetVar(impsym, val, impenv);
	else
	    defineVar(impsym, val, impenv);
    }
    return R_NilValue;
}


attribute_hidden SEXP do_envprofile(SEXP call, SEXP op, SEXP args, SEXP rho)
{
    /* Return a list containing profiling information given a hashed
       environment.  For non-hashed environments, this function
       returns R_NilValue.  This seems appropriate since there is no
       way to test whether an environment is hashed at the R level.
    */
    checkArity(op, args);
    SEXP env, ans = R_NilValue /* -Wall */;
    env = CAR(args);
    if (isEnvironment(env)) {
	if (IS_HASHED(env))
	    ans = R_HashProfile(HASHTAB(env));
    } else
	error("argument must be a hashed environment");
    return ans;
}

SEXP mkCharCE(const char *name, cetype_t enc)
{
    size_t len =  strlen(name);
    if (len > INT_MAX)
	error("R character strings are limited to 2^31-1 bytes");
   return mkCharLenCE(name, (int) len, enc);
}

/* no longer used in R but documented in 2.7.x */
SEXP mkCharLen(const char *name, int len)
{
    return mkCharLenCE(name, len, CE_NATIVE);
}

SEXP mkChar(const char *name)
{
    size_t len =  strlen(name);
    if (len > INT_MAX)
	error("R character strings are limited to 2^31-1 bytes");
    return mkCharLenCE(name, (int) len, CE_NATIVE);
}

attribute_hidden SEXP mkCharWUTF8(const wchar_t *wname)
{
    const void *vmax = vmaxget();
    size_t nb = wcstoutf8(NULL, wname, (size_t)INT_MAX + 2);
    if (nb-1 > INT_MAX) {
	error("R character strings are limited to 2^31-1 bytes");
    }
    char *name = R_alloc(nb, 1);
    nb = wcstoutf8(name, wname, nb);
    SEXP ans = mkCharLenCE(name, (int)(nb-1), CE_UTF8);
    vmaxset(vmax);
    return ans;
}

/* Global CHARSXP cache and code for char-based hash tables */

/* We can reuse the hash structure, but need separate code for get/set
   of values since our keys are char* and not SEXP symbol types.

   Experience has shown that it is better to use a different hash function,
   and a power of 2 for the hash size.
*/

/* char_hash_size MUST be a power of 2 and char_hash_mask ==
   char_hash_size - 1 for x & char_hash_mask to be equivalent to x %
   char_hash_size.
*/
static unsigned int char_hash_size = 65536;
static unsigned int char_hash_mask = 65535;

static unsigned int char_hash(const char *s, int len)
{
    /* djb2 as from http://www.cse.yorku.ca/~oz/hash.html */
    char *p;
    int i;
    unsigned int h = 5381;
    for (p = (char *) s, i = 0; i < len; p++, i++)
	h = ((h << 5) + h) + (*p);
    return h;
}

attribute_hidden void InitStringHash(void)
{
    R_StringHash = R_NewHashTable(char_hash_size);
}

/* #define DEBUG_GLOBAL_STRING_HASH 1 */

/* Resize the global R_StringHash CHARSXP cache */
static void R_StringHash_resize(unsigned int newsize)
{
    SEXP old_table = R_StringHash;
    SEXP new_table, chain, new_chain, val, next;
    unsigned int counter, new_hashcode, newmask;
#ifdef DEBUG_GLOBAL_STRING_HASH
    unsigned int oldsize = HASHSIZE(R_StringHash);
    unsigned int oldpri = HASHPRI(R_StringHash);
    unsigned int newsize, newpri;
#endif

    /* Allocate the new hash table.  This could fail to allocate
       enough memory, and ideally we would recover from that and
       carry over with a table that was getting full.
     */
    /* When using the ATTRIB fields to maintain the chains the chain
       moving is destructive and does not involve allocation.  This is
       therefore the only point where GC can occur. */
    new_table = R_NewHashTable(newsize);
    newmask = newsize - 1;

    /* Rehashing overwrites the links followed by a string lookup. */
    bool outer = R_begin_table_update();
    for (counter = 0; counter < LENGTH(old_table); counter++) {
	chain = VECTOR_ELT(old_table, counter);
	while (!ISNULL(chain)) {
	    val = CXHEAD(chain);
	    next = CXTAIL(chain);
	    new_hashcode = char_hash(CHAR(val), LENGTH(val)) & newmask;
	    new_chain = VECTOR_ELT(new_table, new_hashcode);
	    /* If using a primary slot then increase HASHPRI */
	    if (ISNULL(new_chain))
		SET_HASHPRI(new_table, HASHPRI(new_table) + 1);
	    /* move the current chain link to the new chain */
	    /* this is a destructive modification */
	    new_chain = SET_CXTAIL(val, new_chain);
	    SET_VECTOR_ELT(new_table, new_hashcode, new_chain);
	    chain = next;
	}
    }
    R_StringHash = new_table;
    char_hash_size = newsize;
    char_hash_mask = newmask;
    R_end_table_update(outer);
#ifdef DEBUG_GLOBAL_STRING_HASH
    newsize = HASHSIZE(new_table);
    newpri = HASHPRI(new_table);
    Rprintf("Resized: size %d => %d\tpri %d => %d\n",
	    oldsize, newsize, oldpri, newpri);
#endif
}

static void reportInvalidString(SEXP cval, int actionWhenInvalid)
{
    int oldout = R_OutputCon;
    int olderr = R_ErrorCon;
    R_OutputCon = 2;
    R_ErrorCon = 2;
    REprintf(" ----------- FAILURE REPORT -------------- \n");
    REprintf(" --- failure: %s ---\n", "invalid string was created");
    REprintf(" --- srcref --- \n");
    SrcrefPrompt("", R_getCurrentSrcref());
    REprintf("\n");
    REprintf(" --- call from context --- \n");
    PrintValue(R_GlobalContext->call);
    REprintf(" --- R stacktrace ---\n");
    printwhere();
    REprintf(" --- current native encoding: %s ---\n",
             R_nativeEncoding());
    char *enc = "native/unknown";
    if (IS_LATIN1(cval))
 	enc = "latin1";
    else if (IS_UTF8(cval))
	enc = "UTF-8";
    else if (IS_BYTES(cval))
	enc = "bytes";  // called in error
    REprintf(" --- declared string encoding: %s ---\n", enc);
    REprintf(" --- string (printed):\n");
    PrintValue(cval);
    REprintf(" --- string (bytes with ASCII chars):\n");
    for(int i = 0; i < LENGTH(cval); i++) {
	if (i > 0)
	    REprintf(" ");
	unsigned char b = (unsigned char) CHAR(cval)[i];
	REprintf("%2x", b);
	if (b > 0 && b <= 127) REprintf("(%c) ", b);
    }
    REprintf("\n");
    REprintf(" --- function from context --- \n");
    if (R_GlobalContext->callfun != NULL &&
	TYPEOF(R_GlobalContext->callfun) == CLOSXP)
	PrintValue(R_GlobalContext->callfun);
    REprintf(" --- function search by body ---\n");
    if (R_GlobalContext->callfun != NULL &&
	TYPEOF(R_GlobalContext->callfun) == CLOSXP)
	findFunctionForBody(R_ClosureExpr(R_GlobalContext->callfun));
    REprintf(" ----------- END OF FAILURE REPORT -------------- \n");
    R_OutputCon = oldout;
    R_ErrorCon = olderr;

    if (actionWhenInvalid == 3)
	R_Suicide("invalid string was created");
    else if (actionWhenInvalid > 0) {
	const void *vmax = vmaxget();
	const char *native_str;
	const char *from = "";
	if (IS_UTF8(cval))
	    from = "UTF-8";
	else if (IS_LATIN1(cval))
	    from = "CP1252";

	native_str = reEnc3(CHAR(cval), from, "", 1);
	if (actionWhenInvalid == 1)
	    warning("invalid string %s", native_str);
	else if (actionWhenInvalid == 2)
	    error("invalid string %s", native_str);
	vmaxset(vmax);
    }
}

/* mkCharLenCE - make a character (CHARSXP) variable and set its
   encoding bit.  If a CHARSXP with the same string already exists in
   the global CHARSXP cache, R_StringHash, it is returned.  Otherwise,
   a new CHARSXP is created, added to the cache and then returned. */

SEXP mkCharLenCE(const char *name, int len, cetype_t enc)
{
#ifdef R_LIVE_RUNTIME
    if (R_live_heap) return R_live_intern(name, len, enc);
#endif
    return internChar(name, len, enc, true);
}

static R_INLINE SEXP find_string(SEXP chain, const char *name, int len, int encoding)
{
    for (; chain != R_NilValue; chain = CXTAIL(chain)) {
        SEXP val = CXHEAD(chain);
        if (encoding == (ENC_KNOWN(val) | IS_BYTES(val)) &&
            LENGTH(val) == len && (!len || memcmp(CHAR(val), name, len) == 0))
            return val;
    }
    return R_NilValue;
}

#ifdef R_LIVE_RUNTIME
static R_INLINE SEXP *string_bucket(unsigned int i)
{
    return &((SEXP *) STDVEC_DATAPTR(R_StringHash))[i];
}

static bool string_hash_full(void)
{
    R_xlen_t used = __atomic_load_n(R_live_hash_count(), __ATOMIC_RELAXED);
    return char_hash_size < 1073741824 && used > 0.85 * char_hash_size;
}

/* The weak cache is swept separately on every collection. A bucket
   link, like CXTAIL, is not a strong reference or a generational edge.
   Workers hold a read slot throughout. Only a resize or GC can remove
   an old head. If another insertion wins, check its spelling before
   retrying so neither interpreter can return a duplicate. */
static SEXP publish_string(SEXP value, SEXP *bucket, SEXP head,
                           const char *name, int len, int encoding)
{
    for (;;) {
        SET_CXTAIL(value, head);
        if (__atomic_compare_exchange_n(bucket, &head, value, false,
                                       __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
            if (head == R_NilValue)
                __atomic_fetch_add(R_live_hash_count(), 1, __ATOMIC_RELAXED);
            return value;
        }
        SEXP other = find_string(head, name, len, encoding);
        if (other != R_NilValue) return other;
    }
}
#endif

/* A worker leaves resizing and diagnostic errors to the session. */
static SEXP internChar(const char *name, int len, cetype_t enc, bool session)
{
    SEXP cval, chain;
    unsigned int hashcode;
    int need_enc;
    Rboolean embedNul = FALSE, is_ascii = TRUE;
    static int checkValid = -1;
    static int actionWhenInvalid = 0;

    switch(enc){
    case CE_NATIVE:
    case CE_UTF8:
    case CE_LATIN1:
    case CE_BYTES:
    case CE_SYMBOL:
    case CE_ANY:
	break;
    default:
	if (!session) return R_NilValue;
	error(_("unknown encoding: %d"), enc);
    }
    for (int slen = 0; slen < len; slen++) {
	if ((unsigned int) name[slen] > 127) is_ascii = FALSE;
	if (!name[slen]) embedNul = TRUE;
    }
    if (embedNul) {
	if (!session) return R_NilValue;
	SEXP c;
	/* This is tricky: we want to make a reasonable job of
	   representing this string, and EncodeString() is the most
	   comprehensive */
	c = allocCharsxp(len);
	if (len) memcpy(CHAR_RW(c), name, len);
	switch(enc) {
	case CE_UTF8: SET_UTF8(c); break;
	case CE_LATIN1: SET_LATIN1(c); break;
	case CE_BYTES: SET_BYTES(c); break;
	default: break;
	}
	if (is_ascii) SET_ASCII(c);
	error(_("embedded nul in string: '%s'"),
	      EncodeString(c, 0, 0, Rprt_adj_none));
    }

    if (enc && is_ascii) enc = CE_NATIVE;
    switch(enc) {
    case CE_UTF8: need_enc = UTF8_MASK; break;
    case CE_LATIN1: need_enc = LATIN1_MASK; break;
    case CE_BYTES: need_enc = BYTES_MASK; break;
    default: need_enc = 0;
    }

    unsigned int hash = char_hash(name, len);
    hashcode = hash & char_hash_mask;

    /* Search for a cached value */
#ifdef R_LIVE_RUNTIME
    chain = R_intern_head(string_bucket(hashcode));
#else
    chain = VECTOR_ELT(R_StringHash, hashcode);
#endif
    cval = find_string(chain, name, len, need_enc);
    if (cval == R_NilValue) {
	/* no cached value; need to allocate one and add to the cache */
#ifdef R_LIVE_RUNTIME
        if (!session) {
            if (string_hash_full() || (!is_ascii && checkValid) ||
                enc == CE_SYMBOL || enc == CE_ANY)
                return R_NilValue;
            cval = R_live_new_string(len);
        } else
#endif
            PROTECT(cval = allocCharsxp(len));
	if (len) memcpy(CHAR_RW(cval), name, len);
	switch(enc) {
	case CE_NATIVE:
	    break;          /* don't set encoding */
	case CE_UTF8:
	    SET_UTF8(cval);
	    break;
	case CE_LATIN1:
	    SET_LATIN1(cval);
	    break;
	case CE_BYTES:
	    SET_BYTES(cval);
	    break;
	default:
	    error("unknown encoding mask: %d", enc);
	}
	if (is_ascii) SET_ASCII(cval);
	SET_CACHED(cval);  /* Mark it */
#ifdef R_LIVE_RUNTIME
        if (!session)
            return publish_string(cval, string_bucket(hashcode), chain, name, len, need_enc);
        if (R_live_jobs) {
            /* Session allocation can have collected or resized the
               table. A worker may already have inserted our string. */
            SEXP *bucket = string_bucket(hash & char_hash_mask);
            chain = R_intern_head(bucket);
            SEXP other = find_string(chain, name, len, need_enc);
            if (other == R_NilValue)
                other = publish_string(cval, bucket, chain, name, len, need_enc);
            if (other != cval) {
                UNPROTECT(1);
                return other;
            }
        } else
#endif
        {
            hashcode = hash & char_hash_mask;
            chain = VECTOR_ELT(R_StringHash, hashcode);
            if (ISNULL(chain))
                SET_HASHPRI(R_StringHash, HASHPRI(R_StringHash) + 1);
            chain = SET_CXTAIL(cval, chain);
            SET_VECTOR_ELT(R_StringHash, hashcode, chain);
        }

	/* resize the hash table if necessary with the new entry still
	   protected.
	   Maximum possible power of two is 2^30 for a VECSXP.
	   FIXME: this has changed with long vectors.
	*/
#ifdef R_LIVE_RUNTIME
	if (string_hash_full())
#else
	if (R_HashSizeCheck(R_StringHash) && char_hash_size < 1073741824)
#endif
	    R_StringHash_resize(char_hash_size * 2);

	if (checkValid && !IS_ASCII(cval)) {
	    if (checkValid == -1) {
                bool outer = R_begin_table_update();
		checkValid = 0;
		/* _R_CHECK_STRING_VALIDITY_ = XY (decimal)

		   Y = 0 ... no checks
		   Y = 1 ... check marked strings
		   Y = 2 ... check also native strings

		   X = 0 ... just print
		   X = 1 ... print + issue a warning
		   X = 2 ... print + throw R error
		   X = 3 ... print + abort R

		   This is experimental and will be likely changed or
		   removed.
		*/
		const char *p = getenv("_R_CHECK_STRING_VALIDITY_");
		if (p) {
		    checkValid = atoi(p);
		    actionWhenInvalid = checkValid / 10;
		    checkValid -= actionWhenInvalid * 10;

		    if (checkValid < 0 || checkValid > 2) {
			checkValid = 0;
			actionWhenInvalid = 0;
		    }
		    if (actionWhenInvalid < 0 || actionWhenInvalid > 3)
			actionWhenInvalid = 0;
		}
                R_end_table_update(outer);
	    }
	    if (checkValid >= 1) {
		/* check strings flagged UTF-8 and latin1 */
		if (IS_UTF8(cval)) {
		    if (!utf8Valid(CHAR(cval)))
			reportInvalidString(cval, actionWhenInvalid);
		    UNPROTECT(1);
		    return cval;
		} else if (IS_LATIN1(cval)) {
		    const void *vmax = vmaxget();
		    const wchar_t *dummy = wtransChar2(cval);
		    if (!dummy)
			reportInvalidString(cval, actionWhenInvalid);
		    vmaxset(vmax);
		    UNPROTECT(1);
		    return cval;
		}
	    }
	    if (checkValid >= 2 && !IS_BYTES(cval)) {
		/* check strings flagged native/unknown */
		if (known_to_be_utf8) {
		    if (!utf8Valid(CHAR(cval)))
			reportInvalidString(cval, actionWhenInvalid);
		    UNPROTECT(1);
		    return cval;
		} else if (!mbcsValid(CHAR(cval))) {
		    reportInvalidString(cval, actionWhenInvalid);
		    UNPROTECT(1);
		    return cval;
		}
	    }
	}

	UNPROTECT(1);
    }
    return cval;
}


#ifdef DEBUG_SHOW_CHARSXP_CACHE
/* Call this from gdb with

       call do_show_cache(10)

   for the first 10 cache chains in use. */
void do_show_cache(int n)
{
    int i, j;
    Rprintf("Cache size: %d\n", LENGTH(R_StringHash));
    Rprintf("Cache pri:  %d\n", HASHPRI(R_StringHash));
    for (i = 0, j = 0; j < n && i < LENGTH(R_StringHash); i++) {
	SEXP chain = VECTOR_ELT(R_StringHash, i);
	if (! ISNULL(chain)) {
	    Rprintf("Line %d: ", i);
	    do {
		if (IS_UTF8(CXHEAD(chain)))
		    Rprintf("U");
		else if (IS_LATIN1(CXHEAD(chain)))
		    Rprintf("L");
		else if (IS_BYTES(CXHEAD(chain)))
		    Rprintf("B");
		Rprintf("|%s| ", CHAR(CXHEAD(chain)));
		chain = CXTAIL(chain);
	    } while(! ISNULL(chain));
	    Rprintf("\n");
	    j++;
	}
    }
}

void do_write_cache()
{
    int i;
    FILE *f = fopen("/tmp/CACHE", "w");
    if (f != NULL) {
	fprintf(f, "Cache size: %d\n", LENGTH(R_StringHash));
	fprintf(f, "Cache pri:  %d\n", HASHPRI(R_StringHash));
	for (i = 0; i < LENGTH(R_StringHash); i++) {
	    SEXP chain = VECTOR_ELT(R_StringHash, i);
	    if (! ISNULL(chain)) {
		fprintf(f, "Line %d: ", i);
		do {
		    if (IS_UTF8(CXHEAD(chain)))
			fprintf(f, "U");
		    else if (IS_LATIN1(CXHEAD(chain)))
			fprintf(f, "L");
		    else if (IS_BYTES(CXHEAD(chain)))
			fprintf(f, "B");
		    fprintf(f, "|%s| ", CHAR(CXHEAD(chain)));
		    chain = CXTAIL(chain);
		} while(! ISNULL(chain));
		fprintf(f, "\n");
	    }
	}
	fclose(f);
    }
}
#endif /* DEBUG_SHOW_CHARSXP_CACHE */

// topenv

SEXP topenv(SEXP target, SEXP envir) {
    SEXP env = envir;
    while (env != R_EmptyEnv) {
	if (env == target || env == R_GlobalEnv ||
	    env == R_BaseEnv || env == R_BaseNamespace ||
	    R_IsPackageEnv(env) || R_IsNamespaceEnv(env) ||
	    R_existsVarInFrame(env, R_dot_packageName)) {
	    return env;
	} else {
	    env = R_ParentEnv(env);
	}
    }
    return R_GlobalEnv;
}

/** topenv():
 *
 * .Internal(topenv(envir, matchThisEnv))
 *
 * @return
 */
attribute_hidden SEXP do_topenv(SEXP call, SEXP op, SEXP args, SEXP rho) {
    checkArity(op, args);
    SEXP envir = CAR(args);
    SEXP target = CADR(args); // = matchThisEnv, typically NULL (R_NilValue)
    if (TYPEOF(envir) != ENVSXP) envir = rho; // envir = parent.frame()
    if (target != R_NilValue && TYPEOF(target) != ENVSXP)  target = R_NilValue;
    return topenv(target, envir);
}

attribute_hidden Rboolean isUnmodifiedSpecSym(SEXP sym, SEXP env) {
    if (!IS_SPECIAL_SYMBOL(sym))
	return FALSE;
    for(;env != R_EmptyEnv; env = ENCLOS(env))
	if (!NO_SPECIAL_SYMBOLS(env) && env != R_BaseEnv
		&& env != R_BaseNamespace && R_existsVarInFrame(env, sym))
	    return FALSE;
    return TRUE;
}

attribute_hidden
void findFunctionForBodyInNamespace(SEXP body, SEXP nsenv, SEXP nsname) {
    if (R_IsNamespaceEnv(nsenv) != TRUE)
	error("argument 'nsenv' is not a namespace");
    SEXP args = PROTECT(list3(nsenv /* x */,
	R_TrueValue /* all.names */,
	R_FalseValue /* sorted */));
    SEXP env2listOp = INTERNAL(install("env2list"));

    SEXP elist = do_env2list(R_NilValue, env2listOp, args, R_NilValue);
    PROTECT(elist);
    R_xlen_t n = xlength(elist);
    R_xlen_t i;
    SEXP names = PROTECT(getAttrib(elist, R_NamesSymbol));
    for(i = 0; i < n; i++) {
	SEXP value = VECTOR_ELT(elist, i);
	const char *vname = CHAR(STRING_ELT(names, i));
	/* the constants checking requires shallow comparison */
	if (TYPEOF(value) == CLOSXP && R_ClosureExpr(value) == body)
	    REprintf("Function %s in namespace %s has this body.\n",
		vname,
		CHAR(PRINTNAME(nsname)));
	/* search S4 registry */
	const char *s4prefix = ".__T__";
	if (TYPEOF(value) == ENVSXP &&
		!strncmp(vname, s4prefix, strlen(s4prefix))) {
	    SETCAR(args, value); /* re-use args */
	    SEXP rlist = do_env2list(R_NilValue, env2listOp, args, R_NilValue);
	    PROTECT(rlist);
	    R_xlen_t rn = xlength(rlist);
	    R_xlen_t ri;
	    SEXP rnames = PROTECT(getAttrib(rlist, R_NamesSymbol));
	    for(ri = 0; ri < rn; ri++) {
		SEXP rvalue = VECTOR_ELT(rlist, ri);
		/* the constants checking requires shallow comparison */
		if (TYPEOF(rvalue) == CLOSXP &&
			R_ClosureExpr(rvalue) == body)
		    REprintf("S4 Method %s defined in namespace %s with "
			"signature %s has this body.\n",
			vname + strlen(s4prefix),
			CHAR(PRINTNAME(nsname)),
			CHAR(STRING_ELT(rnames, ri)));
	    }
	    UNPROTECT(2); /* rlist, rnames */
	}
    }
    UNPROTECT(3); /* names, elist, args */
}

/*  findFunctionForBody - for a given function body, try to find a closure and
    the name of its binding (and the name of the package). For debugging. */
attribute_hidden void findFunctionForBody(SEXP body) {
    SEXP nstable = HASHTAB(R_NamespaceRegistry);
    CHECK_HASH_TABLE(nstable);
    int n = length(nstable);
    int i;
    for(i = 0; i < n; i++) {
	SEXP frame = VECTOR_ELT(nstable, i);
	while (frame != R_NilValue) {
	    findFunctionForBodyInNamespace(body, CAR(frame), TAG(frame));
	    frame = CDR(frame);
	}
    }
}
