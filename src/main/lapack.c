/*
 *  R : A Computer Language for Statistical Data Analysis
 *  Copyright (C) 2001-2012 The R Core Team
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
#include <Rdynpriv.h>
#include <Rmodules/Rlapack.h>

static R_LapackRoutines *ptr;
static DllInfo *module;

static int initialized = 0;

static void La_Init(void)
{
    module = R_loadModule("lapack", 1, 1); // -> ../modules/lapack/Lapack.c
    initialized = -1;
    if(!module) return;
    if(!ptr || !ptr->do_lapack)
	error(_("LAPACK routines cannot be accessed in module"));
    initialized = 1;
    return;
}

attribute_hidden void R_lapack_unload(DllInfo *dll)
{
    if (dll == module) {
        module = NULL;
        ptr = NULL;
        initialized = 0;
    }
}

#ifdef R_LIVE_RUNTIME
#include <dlfcn.h>
/* A module built by stock R inlines the session's protection stack.
   Require the installed dispatch table to be the audited one. */
attribute_hidden void R_live_lapack(RLiveJob *job)
{
    if (!initialized) La_Init();
    if (initialized < 1 || !ptr ||
        dlsym(module->handle, "R_ThreadSharedLapack_v1") != ptr) {
        job->failure = "LAPACK module does not support shared-heap workers";
        return;
    }
    R_live_retain_dll(job, module);
    job->lapack = ptr->do_lapack;
}
#endif


attribute_hidden SEXP
do_lapack(SEXP call, SEXP op, SEXP args, SEXP env)
{
    checkArity(op, args);
    CCODE routine;
    bool concurrent = false;
#ifdef R_LIVE_RUNTIME
    if (R_live_heap) {
        RLiveJob *job = R_live->job;
        if (!job->lapack) {
            job->mode = LIVE_LAPACK;
            job->failure = NULL;
            R_live_request(job);
            if (job->failure) R_live_fail("%s", job->failure);
        }
        routine = job->lapack;
        ++job->native_calls;
        concurrent = true;
    }
    else
#endif
    {
        if (!initialized) La_Init();
        if (initialized < 1) error(_("LAPACK routines cannot be loaded"));
        routine = ptr->do_lapack;
#ifdef R_LIVE_RUNTIME
        concurrent = R_live_jobs != 0;
#endif
    }
    /* Some implementations temporarily overwrite the reflectors when
       applying Q. A factorization may be in use by another interpreter. */
    int code = PRIMVAL(op);
    if (concurrent && (code == 300 || code == 301 || code == 303 || code == 304)) {
        SEXP q = PROTECT(duplicate(CAR(args)));
        SEXP local = PROTECT(CONS(q, CDR(args)));
        SEXP value = routine(call, op, local, env);
        UNPROTECT(2);
        return value;
    }
    return routine(call, op, args, env);
}

R_LapackRoutines *
R_setLapackRoutines(R_LapackRoutines *routines)
{
    R_LapackRoutines *tmp;
    tmp = ptr;
    ptr = routines;
    return(tmp);
}
