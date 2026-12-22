/*
 *  R : A Computer Language for Statistical Data Analysis
 *  Copyright (C) 2011   The R Core Team.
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

#include "parallel.h"
#include "rngstream.h"

static const R_CMRG_Jump cmrg_substream = { {
    {
        {      82758667, 1871391091, 4127413238 },
        {    3672831523,   69195019, 1871391091 },
        {    3672091415, 3528743235,   69195019 }
    },
    {
        {    1511326704, 3759209742, 1610795712 },
        {    4292754251, 1511326704, 3889917532 },
        {    3859662829, 4292754251, 3708466080 }
    }
} };

static SEXP advance(SEXP x, const R_CMRG_Jump *jump)
{
    unsigned int seed[6];
    for (int i = 0; i < 6; i++) seed[i] = (unsigned int) INTEGER(x)[i+1];
    cmrg_jump(jump, seed);
    SEXP ans = allocVector(INTSXP, 7);
    INTEGER(ans)[0] = INTEGER(x)[0];
    for (int i = 0; i < 6; i++) INTEGER(ans)[i+1] = (int) seed[i];
    return ans;
}

SEXP nextStream(SEXP x)
{
    return advance(x, &cmrg_stream);
}

SEXP nextSubStream(SEXP x)
{
    return advance(x, &cmrg_substream);
}
