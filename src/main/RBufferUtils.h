/*
 *  R : A Computer Language for Statistical Data Analysis
 *  Copyright (C) 1998--2007 The R Core Team.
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

#ifndef R_BUFFER_UTILS
#define R_BUFFER_UTILS

/* used in bind.c character.c deparse.c, printutils.c, saveload.c
   scan.c seq.c sysutils.c */

typedef struct {
 char *data;
 size_t bufsize;
 size_t defaultSize;
} R_StringBuffer;

/* Each encoder returns a pointer that stays valid until its next call. */
#define R_ENCODE_SIZE 1000
typedef struct {
    char logical[R_ENCODE_SIZE], integer[R_ENCODE_SIZE], raw[10];
    char env[R_ENCODE_SIZE], extptr[R_ENCODE_SIZE];
    char real[R_ENCODE_SIZE], real_dec[2*R_ENCODE_SIZE];
    char drop[R_ENCODE_SIZE], drop_dec[2*R_ENCODE_SIZE];
    char real2[R_ENCODE_SIZE], cplx[R_ENCODE_SIZE + 3];
} R_EncodeBuffers;

#ifdef R_LIVE_RUNTIME
struct RLiveBuffers {
    R_StringBuffer bind, paste, character, string;
    R_EncodeBuffers encode;
    char last_error[R_ERROR_BUFFER_SIZE + 1], condition[R_ERROR_BUFFER_SIZE];
    char path[R_PATH_MAX];
};
#endif

/* code in ./memory.c : */
/* Note that R_StringBuffer *buf needs to be initialized before call */
void *R_AllocStringBuffer(size_t blen, R_StringBuffer *buf);
void R_FreeStringBuffer(R_StringBuffer *buf);
void R_FreeStringBufferL(R_StringBuffer *buf);

#endif
