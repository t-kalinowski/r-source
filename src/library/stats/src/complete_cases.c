/*
 *  R : A Computer Language for Statistical Data Analysis
 *  Copyright (C) 1995, 1996  Robert Gentleman and Ross Ihaka
 *  Copyright (C) 1997-2025   The R Core Team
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

#include <R.h>
#include <Rinternals.h>

#include "statsErr.h"

#define R_MSG_type	_("invalid 'type' (%s) of argument")


/* Formerly in src/main/summary.c */

/* A column may itself be a matrix. Mark rows in place, keeping one
   read-only data pointer per input so ALTREP views stay shared. */
static void mark_missing(SEXP column, int *complete, int rows)
{
    int n = LENGTH(column);
    if (!n) return;
    PROTECT(column);
    switch (TYPEOF(column)) {
    case INTSXP:
    case LGLSXP: {
	const int *x = TYPEOF(column) == INTSXP ?
	    INTEGER_RO(column) : LOGICAL_RO(column);
	for (int i = 0; i < n; i++)
	    if (x[i] == NA_INTEGER) complete[i % rows] = 0;
	break;
    }
    case REALSXP: {
	const double *x = REAL_RO(column);
	for (int i = 0; i < n; i++)
	    if (ISNAN(x[i])) complete[i % rows] = 0;
	break;
    }
    case CPLXSXP: {
	const Rcomplex *x = COMPLEX_RO(column);
	for (int i = 0; i < n; i++)
	    if (ISNAN(x[i].r) || ISNAN(x[i].i)) complete[i % rows] = 0;
	break;
    }
    case STRSXP:
	for (int i = 0; i < n; i++)
	    if (STRING_ELT(column, i) == NA_STRING) complete[i % rows] = 0;
	break;
    default:
	error(R_MSG_type, type2char(TYPEOF(column)));
    }
    UNPROTECT(1);
}

/* complete.cases(.) */
SEXP compcases(SEXP args)
{
    SEXP s, t, u, rval;
    int i, len;

    args = CDR(args);

    len = -1;

    for (s = args; s != R_NilValue; s = CDR(s)) {
	if (isList(CAR(s))) {
	    for (t = CAR(s); t != R_NilValue; t = CDR(t))
		if (isMatrix(CAR(t))) {
		    u = getAttrib(CAR(t), R_DimSymbol);
		    if (len < 0)
			len = INTEGER_ELT(u, 0);
		    else if (len != INTEGER_ELT(u, 0))
			goto bad;
		}
		else if (isVector(CAR(t))) {
		    if (len < 0)
			len = LENGTH(CAR(t));
		    else if (len != LENGTH(CAR(t)))
			goto bad;
		}
		else
		    error(R_MSG_type, type2char(TYPEOF(CAR(t))));
	}
	/* FIXME : Need to be careful with the use of isVector() */
	/* since this includes lists and expressions. */
	else if (isNewList(CAR(s))) {
	    int it, nt;
	    t = CAR(s);
	    nt = length(t);
	    /* 0-column data frames are a special case */
	    if(nt) {
		for (it = 0 ; it < nt ; it++) {
		    if (isMatrix(VECTOR_ELT(t, it))) {
			u = getAttrib(VECTOR_ELT(t, it), R_DimSymbol);
			if (len < 0)
			    len = INTEGER_ELT(u, 0);
			else if (len != INTEGER_ELT(u, 0))
			    goto bad;
		    }
		    else if (isVector(VECTOR_ELT(t, it))) {
			if (len < 0)
			    len = LENGTH(VECTOR_ELT(t, it));
			else if (len != LENGTH(VECTOR_ELT(t, it)))
			    goto bad;
		    }
		    else
			error(R_MSG_type, "unknown");
		}
	    } else {
		u = getAttrib(t, R_RowNamesSymbol);
		if (!isNull(u)) {
		    if (len < 0)
			len = LENGTH(u);
		    else if (len != LENGTH(u))
			goto bad;
		}
	    }
	}
	else if (isMatrix(CAR(s))) {
	    u = getAttrib(CAR(s), R_DimSymbol);
	    if (len < 0)
		len = INTEGER_ELT(u, 0);
	    else if (len != INTEGER_ELT(u, 0))
		goto bad;
	}
	else if (isVector(CAR(s))) {
	    if (len < 0)
		len = LENGTH(CAR(s));
	    else if (len != LENGTH(CAR(s)))
		goto bad;
	}
	else
	    error(R_MSG_type, type2char(TYPEOF(CAR(s))));
    }

    if (len < 0)
	error(_("no input has determined the number of cases"));
    PROTECT(rval = allocVector(LGLSXP, len));
    int *complete = LOGICAL(rval);
    for (i = 0; i < len; i++) complete[i] = 1;
    for (s = args; s != R_NilValue; s = CDR(s)) {
	if (isList(CAR(s))) {
	    for (t = CAR(s); t != R_NilValue; t = CDR(t))
		mark_missing(CAR(t), complete, len);
	}
	if (isNewList(CAR(s))) {
	    t = CAR(s);
	    int nt = length(t);
	    for (int it = 0; it < nt; it++)
		mark_missing(VECTOR_ELT(t, it), complete, len);
	}
	else mark_missing(CAR(s), complete, len);
    }
    UNPROTECT(1);
    return rval;

 bad:
    error(_("not all arguments have the same length"));
    return R_NilValue; /* -Wall */
}
