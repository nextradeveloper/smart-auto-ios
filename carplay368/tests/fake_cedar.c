/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* Stand-in for the dash's libvdecoder.so: one NV21 picture for each frame, from a pool
 * of 4 buffers. It ends the process with 90 or more when it is used wrongly. */
#include "../src/receiver/include/c703_cedar_vendor.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#define NEED(what, code) do { if (!(what)) { fprintf(stderr, "cedar misuse %d\n", code); _exit(code); } } while (0)
enum { POOL = 4 };
struct decoder { VideoPicture pictures[POOL]; int out[POOL], ready, pending, holding; char stream[1 << 20]; };
static int alive;

void *CreateVideoDecoder(void) { NEED(!alive++, 90); return calloc(1, sizeof(struct decoder)); }
int InitializeVideoDecoder(void *p, VideoStreamInfo *i, VConfig *c) {
    struct decoder *d = p;
    NEED(i->eCodecFormat == 0x115 && i->nCodecSpecificDataLen > 4 && i->bIsFramePackage == 1, 91);
    NEED(c->eOutputPixelFormat == 5 && c->nDisplayHoldingFrameBufferNum == 2, 92);
    d->ready = -1;
    return 0;
}
void DestroyVideoDecoder(void *p) {
    struct decoder *d = p;
    for (int i = 0; i < POOL; ++i) NEED(!d->out[i], 93);
    --alive;
    free(d);
}
int RequestVideoStreamBuffer(void *p, int n, char **a, int *an, char **b, int *bn, int stream) {
    struct decoder *d = p;
    (void)stream;
    NEED(n > 0 && n < (int)sizeof(d->stream), 94);
    *a = d->stream; *an = 100; *b = d->stream + 100; *bn = (int)sizeof(d->stream) - 100; /* a ring that wraps */
    return 0;
}
int SubmitVideoStreamData(void *p, VideoStreamDataInfo *i, int stream) {
    struct decoder *d = p;
    (void)stream;
    NEED(i->pData == d->stream && !memcmp(d->stream, "\0\0\0\1", 4) && i->bValid, 95);
    if (getenv("FAKE_CEDAR_HANG") && ++d->holding > 3) for (;;) pause();
    d->pending = 1;
    return 0;
}
int DecodeVideoStream(void *p, int eos, int k, int b, int64_t t) {
    struct decoder *d = p;
    (void)eos; (void)k; (void)b; (void)t;
    if (!d->pending) return 5;
    for (int i = 0; i < POOL; ++i) {
        if (d->out[i]) continue;
        d->pictures[i] = (VideoPicture){.nID = i, .ePixelFormat = 5, .nWidth = 1280, .nHeight = 528, .nLineStride = 1280,
            .nBottomOffset = 524, .nRightOffset = 1280, .phyYBufAddr = 0x40000000u, .phyCBufAddr = 0x40000000u + 1280u * 544u,
            .nBufFd = 100 + i, .matrix_coeffs = 1};
        d->ready = i;
        d->pending = 0;
        return 1;
    }
    return 4;
}
VideoPicture *RequestPicture(void *p, int stream) {
    struct decoder *d = p;
    (void)stream;
    if (d->ready < 0) return NULL;
    const int i = d->ready;
    d->ready = -1;
    d->out[i] = 1;
    return &d->pictures[i];
}
int ReturnPicture(void *p, VideoPicture *v) {
    struct decoder *d = p;
    NEED(v >= d->pictures && v < d->pictures + POOL && d->out[v - d->pictures], 96);
    d->out[v - d->pictures] = 0;
    return 0;
}
void CedarPluginVDInit(void);
void CedarPluginVDInit(void) {}
