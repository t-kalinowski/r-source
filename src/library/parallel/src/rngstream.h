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

/* Shared with the task generator in src/main/RNG.c. */
#ifndef R_CMRG_STREAM_H
#define R_CMRG_STREAM_H
#include <stdint.h>

typedef struct { uint_least64_t a[2][3][3]; } R_CMRG_Jump;
static const uint_least64_t cmrg_modulus[] = {4294967087U, 4294944443U};

static const R_CMRG_Jump cmrg_stream = { {
    {
        {    2427906178, 3580155704,  949770784 },
        {     226153695, 1230515664, 3580155704 },
        {    1988835001,  986791581, 1230515664 }
    },
    {
        {    1464411153,  277697599, 1610723613 },
        {      32183930, 1464411153, 1022607788 },
        {    2824425944,   32183930, 2093834863 }
    }
} };

/* Reduce after each term, as a full dot product can exceed 64 bits. */
static inline void cmrg_jump(const R_CMRG_Jump *jump, unsigned int *state)
{
    for (int part = 0; part < 2; part++, state += 3) {
        unsigned int next[3];
        for (int i = 0; i < 3; i++) {
            uint_least64_t sum = 0;
            for (int j = 0; j < 3; j++)
                sum = (sum + jump->a[part][i][j] * state[j]) % cmrg_modulus[part];
            next[i] = (unsigned int) sum;
        }
        for (int i = 0; i < 3; i++) state[i] = next[i];
    }
}
#endif
