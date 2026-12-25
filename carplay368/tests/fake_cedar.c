/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* Stand-in for the dash's libvdecoder.so and libawh264.so. The decoding itself is done by
 * h264d368 (libavcodec) over a socket, so the pictures are real ones.
 *
 * It is no kinder than the dash's library: the caller's pointers show what is in the cache, which
 * is an old picture until flush_cache is called for that part; the rows below the shown picture hold
 * rubbish; the stream goes through a ring that wraps; there are few pictures, and none is given
 * while they are all out. It ends the process with 90 or more when it is used wrongly.
 *
 * Like libawh264.so it keeps each picture until the next one is there, unless it is told not to
 * (commonConfigFlag 1). With FAKE_CEDAR_HOLDS it always does: a library that does not know the flag.
 *
 * Build it so that it needs nothing newer than the C library of the dash:
 *   gcc -shared -fPIC -O1 fake_cedar.c -o libvdecoder.so */
#include "../src/receiver/include/c703_cedar_vendor.h"
#include "fake_cedar.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#define NEED(what, code) do { if (!(what)) { fprintf(stderr, "cedar misuse %d\n", code); _exit(code); } } while (0)
enum { POOL = 6, RING = 1 << 21 };

struct picture { VideoPicture v; uint8_t *cache, *memory; int size, out; };
struct decoder {
    struct picture pictures[POOL];
    int link, format, ready, queued, hang_after, holds, kept;    /* kept: a picture, or -1 */
    size_t used;               /* where in the ring the next piece goes */
    char *ring, *piece;
    VideoStreamDataInfo pending;
};
static int alive;
static struct decoder *current;

static void talk(int fd, void *data, size_t size, int out) {
    char *p = data;
    while (size) {
        const ssize_t n = out ? send(fd, p, size, MSG_NOSIGNAL) : recv(fd, p, size, 0);
        NEED(n > 0, 89);       /* is h264d368 running? */
        p += n;
        size -= (size_t)n;
    }
}

/* ---- memory ---- */

static void flush_cache(void *address, int size) {
    for (int i = 0; current && i < POOL; ++i) {
        struct picture *p = &current->pictures[i];
        const uint8_t *a = address;
        if (!p->cache || a < p->cache || a >= p->cache + p->size) continue;
        NEED(size > 0 && a + size <= p->cache + p->size, 97);
        const size_t from = (size_t)(a - p->cache) & ~63ul, to = ((size_t)(a - p->cache) + (size_t)size + 63) & ~63ul;
        memcpy(p->cache + from, p->memory + from, (to < (size_t)p->size ? to : (size_t)p->size) - from);
        return;
    }
    NEED(0, 98);
}
static const struct c703_cedar_memops memops = {.flush_cache = flush_cache};

static void place(struct decoder *d, struct picture *p, const struct fake_picture *h) {
    const int w = (h->width + 15) & ~15, rows = (h->height + 15) & ~15, size = w * rows * 3 / 2;
    if (p->size != size) {
        if (p->size) { munmap(p->cache, (size_t)p->size); munmap(p->memory, (size_t)p->size); }
        p->size = size;
        p->cache = mmap(NULL, (size_t)size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        p->memory = mmap(NULL, (size_t)size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        NEED(p->cache != MAP_FAILED && p->memory != MAP_FAILED, 99);
        memset(p->cache, 0x33, (size_t)size);
    }
    memset(p->memory, 0xc7, (size_t)size);
    char *planes[3];
    const int c_width = (h->width + 1) / 2, c_height = (h->height + 1) / 2;
    char *in = malloc((size_t)(h->width * h->height + 2 * c_width * c_height));
    NEED(in, 99);
    talk(d->link, in, (size_t)(h->width * h->height + 2 * c_width * c_height), 0);
    for (int y = 0; y < h->height; ++y) memcpy(p->memory + y * w, in + y * h->width, (size_t)h->width);
    planes[0] = (char *)p->cache;
    const char *u = in + h->width * h->height, *v = u + c_width * c_height;
    uint8_t *c = p->memory + w * rows;
    for (int y = 0; y < c_height; ++y)
        for (int x = 0; x < c_width; ++x) {
            if (d->format == 1) {
                c[y * w / 2 + x] = (uint8_t)u[y * c_width + x];
                c[w * rows / 4 + y * w / 2 + x] = (uint8_t)v[y * c_width + x];
            } else {
                c[y * w + x * 2] = (uint8_t)v[y * c_width + x];
                c[y * w + x * 2 + 1] = (uint8_t)u[y * c_width + x];
            }
        }
    free(in);
    if (getenv("FAKE_CEDAR_WRONG")) p->memory[w * rows / 2] ^= 1;      /* one sample, by one step */
    planes[1] = planes[0] + w * rows;
    planes[2] = d->format == 1 ? planes[1] + w * rows / 4 : NULL;
    p->v = (VideoPicture){.nID = (int)(p - d->pictures), .ePixelFormat = d->format, .nWidth = w, .nHeight = rows,
        .nLineStride = w, .nBottomOffset = h->height, .nRightOffset = h->width, .nPts = d->pending.nPts,
        .pData0 = planes[0], .pData1 = planes[1], .pData2 = planes[2], .nBufFd = 100,
        .video_full_range_flag = h->full_range, .matrix_coeffs = h->matrix};
}

/* ---- the library's calls ---- */

void *CreateVideoDecoder(void) {
    NEED(!alive++, 90);
    current = calloc(1, sizeof(*current));
    return current;
}

int InitializeVideoDecoder(void *p, VideoStreamInfo *i, VConfig *c) {
    struct decoder *d = p;
    NEED(i->eCodecFormat == 0x115 && i->nCodecSpecificDataLen > 4 && i->nCodecSpecificDataLen <= 1024 &&
         i->bIsFramePackage == 1, 91);
    NEED((c->eOutputPixelFormat == 1 || c->eOutputPixelFormat == 5) && !c->nDisplayHoldingFrameBufferNum, 92);
    d->format = getenv("FAKE_CEDAR_NV21") ? 5 : c->eOutputPixelFormat;
    d->ready = d->kept = -1;
    d->holds = getenv("FAKE_CEDAR_HOLDS") || !(c->commonConfigFlag & 1);
    d->hang_after = getenv("FAKE_CEDAR_HANG") ? atoi(getenv("FAKE_CEDAR_HANG")) : -1;
    d->ring = malloc(RING);
    d->piece = malloc(RING);
    d->used = RING - 4096;
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    strcpy(a.sun_path + 1, FAKE_CEDAR_SOCKET);
    d->link = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    NEED(d->ring && d->piece && !connect(d->link, (struct sockaddr *)&a,
         (socklen_t)(sizeof(a.sun_family) + 1 + strlen(FAKE_CEDAR_SOCKET))), 89);
    uint32_t size = (uint32_t)i->nCodecSpecificDataLen;
    talk(d->link, &size, 4, 1);
    talk(d->link, i->pCodecSpecificData, size, 1);
    c->memops = (void *)&memops;
    return 0;
}

void DestroyVideoDecoder(void *p) {
    struct decoder *d = p;
    for (int i = 0; i < POOL; ++i) {
        NEED(!d->pictures[i].out, 93);
        if (d->pictures[i].size) {
            munmap(d->pictures[i].cache, (size_t)d->pictures[i].size);
            munmap(d->pictures[i].memory, (size_t)d->pictures[i].size);
        }
    }
    --alive;
    close(d->link);
    free(d->ring);
    free(d->piece);
    free(d);
    current = NULL;
}

int RequestVideoStreamBuffer(void *p, int n, char **a, int *an, char **b, int *bn, int stream) {
    struct decoder *d = p;
    (void)stream;
    NEED(n > 0 && n < RING, 94);
    const int to_end = (int)(RING - d->used);
    *a = d->ring + d->used;
    *an = n < to_end ? n : to_end;
    *b = n > to_end ? d->ring : NULL;
    *bn = n - *an;
    return 0;
}

int SubmitVideoStreamData(void *p, VideoStreamDataInfo *i, int stream) {
    struct decoder *d = p;
    (void)stream;
    NEED(i->pData == d->ring + d->used && i->bValid && i->bIsFirstPart && i->bIsLastPart && !d->queued, 95);
    const size_t to_end = RING - d->used, size = (size_t)i->nLength, first = size < to_end ? size : to_end;
    memcpy(d->piece, d->ring + d->used, first);
    memcpy(d->piece + first, d->ring, size - first);
    NEED(!memcmp(d->piece, "\0\0\0\1", 4), 95);
    d->used = (d->used + size) % RING;
    d->pending = *i;
    d->queued = 1;
    return 0;
}

int DecodeVideoStream(void *p, int eos, int k, int b, int64_t t) {
    struct decoder *d = p;
    (void)eos; (void)k; (void)b; (void)t;
    if (!d->queued) {
        NEED(d->holds, 97);                         /* each call may wait for the video engine: none in vain */
        return 5;
    }
    if (d->hang_after >= 0 && !d->hang_after--) for (;;) pause();
    int i = 0;
    while (i < POOL && (d->pictures[i].out || i == d->kept)) ++i;
    if (i == POOL) return 4;
    d->queued = 0;
    uint32_t size = (uint32_t)d->pending.nLength;
    struct fake_picture h;
    talk(d->link, &size, 4, 1);
    talk(d->link, d->piece, size, 1);
    talk(d->link, &h, sizeof(h), 0);
    if (h.width <= 0) return 0;                     /* nothing came of it */
    /* the picture asked for longest ago is used again, with what was in it still in the cache */
    static int last;
    for (int n = 1; n <= POOL; ++n)
        if (!d->pictures[(last + n) % POOL].out && (last + n) % POOL != d->kept) { i = (last + n) % POOL; break; }
    last = i;
    place(d, &d->pictures[i], &h);
    d->ready = d->holds ? d->kept : i;
    if (d->holds) d->kept = i;
    return 1;
}

VideoPicture *RequestPicture(void *p, int stream) {
    struct decoder *d = p;
    (void)stream;
    if (d->ready < 0) return NULL;
    const int i = d->ready;
    d->ready = -1;
    d->pictures[i].out = 1;
    return &d->pictures[i].v;
}

int ReturnPicture(void *p, VideoPicture *v) {
    struct decoder *d = p;
    NEED(v->nID >= 0 && v->nID < POOL && v == &d->pictures[v->nID].v && d->pictures[v->nID].out, 96);
    d->pictures[v->nID].out = 0;
    memset(d->pictures[v->nID].cache, 0x33, 4096);  /* what is read after this is not the picture */
    return 0;
}

void CedarPluginVDInit(void);
void CedarPluginVDInit(void) {}
