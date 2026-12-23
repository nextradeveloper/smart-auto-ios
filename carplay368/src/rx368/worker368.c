/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* worker368: H.264 in, a hardware layer out, in a process of its own.
 *
 * It uses the dash's own decoder libraries, so it is linked against the dash's
 * glibc, while rx368 is static. The decoder calls and the protocol on
 * descriptor 3 are those of cedar_worker.c in evoking6/zontes-carplay (GPL-3.0);
 * the display side is new: the decoder's own buffer goes to the display engine
 * by its dma-buf, so no pixel is copied, and the Launcher is not touched.
 *
 * A picture stays on the screen until the phone sends another, and CarPlay sends
 * one only when something changes. So the picture shown is kept from the decoder,
 * and "show" puts it back without waiting for the phone. */
#define _GNU_SOURCE
#include "c703_cedar_protocol.h"
#include "c703_cedar_vendor.h"
#include "c703_ram_log.h"
#include "c703_screen.h"
#include "disp368.h"
#include "link368.h"

#include <dlfcn.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#if defined(__aarch64__) && !defined(RX368_TEST)
/* No crt1.o of the dash's glibc is at hand, so the start code is here. */
__asm__(".global _start\n_start:\nmov x5, x0\nldr x1, [sp]\nadd x2, sp, #8\nmov x6, sp\n"
        "mov x3, xzr\nmov x4, xzr\nadrp x0, main\nadd x0, x0, :lo12:main\n"
        "bl __libc_start_main\nbrk #0\n");
#endif

enum { FORMAT_YUV420P = 1, FORMAT_NV21 = 5, FORMAT_NV12 = 6 };
/* A new configuration takes effect at the next refresh; until then the display
 * still reads the buffer before it. */
enum { HELD = 2 };

struct worker {
    void *cedar, *plugin, *decoder;
    void *(*create)(void);
    int (*initialize)(void *, VideoStreamInfo *, VConfig *);
    void (*destroy)(void *);
    int (*request_buffer)(void *, int, char **, int *, char **, int *, int);
    int (*submit)(void *, VideoStreamDataInfo *, int);
    int (*decode)(void *, int, int, int, int64_t);
    VideoPicture *(*picture)(void *, int);
    int (*give_back)(void *, VideoPicture *);
    VConfig config;
    uint8_t *input;

    VideoPicture *held[HELD];     /* [0] is the newest */
    int disp;
    struct disp_rect area;
    struct disp_layer layer;      /* the newest picture as a layer */
    bool have_picture, wanted, on;

    uint32_t shown;
    int width, height, decode_result, result;
    bool awaiting_idr;
    const char *stage;
};

static int failed(struct worker *w, const char *stage, int result) {
    w->stage = stage;
    w->result = result;
    return -1;
}

static int respond(const struct worker *w, int status, uint32_t count) {
    if (status) {
        char line[512];
        const int n = snprintf(line, sizeof(line),
            "{\"stage\":\"%s\",\"result\":%d,\"decode_result\":%d,\"width\":%d,\"height\":%d,\"shown\":%u}\n",
            w->stage ? w->stage : "start", w->result, w->decode_result, w->width, w->height, w->shown);
        (void)c703_ram_log_write(C703_RAM_LOG_CEDAR, line, (size_t)n);
    }
    uint8_t reply[C703_CEDAR_REPLY] = {0};
    c703_cedar_put32(reply, status ? 1u : 0u);
    c703_cedar_put32(reply + 4, (uint32_t)w->width);
    c703_cedar_put32(reply + 8, (uint32_t)w->height);
    c703_cedar_put32(reply + 12, count);
    return c703_cedar_send(C703_CEDAR_SOCKET_FD, reply, sizeof(reply));
}

/* ---- the layer ---- */

static void layer_off(struct worker *w) {
    if (!w->on) return;
    (void)disp_off(w->disp, w->layer.channel, w->layer.layer);
    (void)unlink(LAYER_FILE);
    w->on = false;
}

/* Put the newest picture on the screen, or take it off, as asked. */
static int layer_update(struct worker *w) {
    if (!w->wanted || !w->have_picture) {
        layer_off(w);
        return 0;
    }
    if (!w->on) {
        /* Chosen again every time: the dash's own camera picture may have come or gone. */
        struct disp_place place;
        /* Every video channel busy (the dash's camera page): try again with the next picture. */
        if (!disp_find_place(w->disp, &place)) return 0;
        w->layer.channel = place.channel;
        w->layer.layer = place.layer;
        w->layer.zorder = (uint8_t)place.zorder;
        char line[32];
        const int n = snprintf(line, sizeof(line), "%u %u\n", place.channel, place.layer);
        if (c703_ram_log_write(LAYER_FILE, line, (size_t)n)) return failed(w, "layer-file", -1);
        w->on = true;
    }
    w->layer.enable = 1;
    if (disp_set(w->disp, &w->layer)) {
        layer_off(w);
        return failed(w, "set-layer", -1);
    }
    return 0;
}

static int describe(struct worker *w, const VideoPicture *p) {
    const int width = p->nRightOffset - p->nLeftOffset, height = p->nBottomOffset - p->nTopOffset;
    const int stride = p->nLineStride;
    if (p->nLeftOffset < 0 || p->nTopOffset < 0 || width <= 0 || height <= 0 || p->nRightOffset > p->nWidth ||
        p->nBottomOffset > p->nHeight || stride < p->nWidth || p->nBufFd <= 0 || p->b10BitPicFlag ||
        p->bEnableAfbcFlag) return failed(w, "picture", p->ePixelFormat);
    /* The chroma follows the luma in the same buffer; how many rows down is what
     * the decoder says, which may be more than the height it reports. */
    unsigned rows = (unsigned)p->nHeight;
    if (p->phyCBufAddr > p->phyYBufAddr) {
        const uintptr_t gap = p->phyCBufAddr - p->phyYBufAddr;
        if (gap % (unsigned)stride || gap / (unsigned)stride < rows || gap / (unsigned)stride > rows + 64u)
            return failed(w, "planes", (int)(gap / (unsigned)stride));
        rows = (unsigned)(gap / (unsigned)stride);
    }
    uint32_t format;
    switch (p->ePixelFormat) {
        case FORMAT_NV21: format = DISP_NV21; break;
        case FORMAT_NV12: format = DISP_NV12; break;
        case FORMAT_YUV420P: format = DISP_YUV420P; break;
        default: return failed(w, "pixel-format", p->ePixelFormat);
    }
    const unsigned channel = w->layer.channel, layer = w->layer.layer;
    const uint8_t zorder = w->layer.zorder;
    const bool bt709 = p->matrix_coeffs == 1 || (p->matrix_coeffs != 5 && p->matrix_coeffs != 6 && height >= 720);
    w->layer = (struct disp_layer){
        .zorder = zorder, .alpha_mode = 1, .alpha_value = 0xff,
        .win = {w->area.x, w->area.y, w->area.w, w->area.h},
        .fd = p->nBufFd,
        .size = {{(uint32_t)stride, rows}, {(uint32_t)stride / 2, rows / 2}, {(uint32_t)stride / 2, rows / 2}},
        .align = {4, 4, 4},
        .format = format,
        .color_space = (uint32_t)(bt709 ? DISP_BT709 : DISP_BT601) + (p->video_full_range_flag ? DISP_FULL_RANGE : 0u),
        .crop = {(int64_t)p->nLeftOffset << 32, (int64_t)p->nTopOffset << 32,
                 (int64_t)width << 32, (int64_t)height << 32},
        .metadata_fd = -1, .channel = channel, .layer = layer,
    };
    w->width = width;
    w->height = height;
    w->have_picture = true;
    return 0;
}

/* ---- the decoder ---- */

static int give_back(struct worker *w, VideoPicture *p) {
    const int rc = p ? w->give_back(w->decoder, p) : 0;
    return rc ? failed(w, "return-picture", rc) : 0;
}

/* Take p from the decoder and show it. The one before it is kept too. */
static int present(struct worker *w, VideoPicture *p) {
    if (describe(w, p) || layer_update(w)) {
        (void)w->give_back(w->decoder, p);
        return -1;
    }
    if (w->on || !w->wanted) ++w->shown;
    VideoPicture *old = w->held[HELD - 1];
    for (unsigned i = HELD - 1; i; --i) w->held[i] = w->held[i - 1];
    w->held[0] = p;
    return give_back(w, old);
}

static void close_decoder(struct worker *w, bool hide) {
    /* The display holds the buffer it shows, so when only the codec settings
     * change the last picture can stay up until the next one. It cannot be put
     * back after that, because its descriptor is gone. */
    if (hide) layer_off(w);
    w->have_picture = false;
    if (!w->decoder) return;
    for (unsigned i = 0; i < HELD; ++i) {
        (void)give_back(w, w->held[i]);
        w->held[i] = NULL;
    }
    w->destroy(w->decoder);
    w->decoder = NULL;
}

static int load(struct worker *w) {
    w->cedar = dlopen("libvdecoder.so", RTLD_NOW | RTLD_GLOBAL);
    w->plugin = w->cedar ? dlopen("libawh264.so", RTLD_NOW | RTLD_LOCAL) : NULL;
    if (!w->cedar || !w->plugin) return failed(w, "libraries", 0);
#define LOAD(member, symbol) \
    *(void **)&w->member = dlsym(w->cedar, symbol); \
    if (!w->member) return failed(w, symbol, 0);
    LOAD(create, "CreateVideoDecoder")
    LOAD(initialize, "InitializeVideoDecoder")
    LOAD(destroy, "DestroyVideoDecoder")
    LOAD(request_buffer, "RequestVideoStreamBuffer")
    LOAD(submit, "SubmitVideoStreamData")
    LOAD(decode, "DecodeVideoStream")
    LOAD(picture, "RequestPicture")
    LOAD(give_back, "ReturnPicture")
#undef LOAD
    void (*add_h264)(void);
    *(void **)&add_h264 = dlsym(w->plugin, "CedarPluginVDInit");
    if (!add_h264) return failed(w, "CedarPluginVDInit", 0);
    add_h264();
    w->disp = open("/dev/disp", O_RDWR | O_CLOEXEC);
    struct disp_layer probe;
    if (w->disp < 0 || disp_get(w->disp, 0, 0, &probe)) return failed(w, "display", w->disp);
    const char *area = getenv(AREA_ENV);
    if (!area || sscanf(area, "%d,%d,%d,%d", &w->area.x, &w->area.y, &w->area.w, &w->area.h) != 4 ||
        w->area.x < 0 || w->area.y < 0 || w->area.w <= 0 || w->area.h <= 0) return failed(w, "area", 0);
    return 0;
}

static int configure(struct worker *w, const uint8_t *data, size_t size, bool keep) {
    close_decoder(w, !keep);
    if (size > 1024u) return failed(w, "config-size", (int)size); /* libawh264 copies it into 1024 bytes */
    w->decoder = w->create();
    if (!w->decoder) return failed(w, "create", 0);
    VideoStreamInfo info = {.eCodecFormat = 0x115, .nCodecSpecificDataLen = (int)size,
        .pCodecSpecificData = (char *)data, .bIsFramePackage = 1};
    w->config = (VConfig){.eOutputPixelFormat = FORMAT_NV21, .bIsFullFramePerPiece = 1,
        .nDisplayHoldingFrameBufferNum = HELD};
    w->awaiting_idr = true;
    const int rc = w->initialize(w->decoder, &info, &w->config);
    return rc ? failed(w, "configure", rc) : 0;
}

static int drain(struct worker *w, bool display) {
    /* Only the newest picture is worth showing; the others go straight back. */
    VideoPicture *last = NULL, *next;
    while ((next = w->picture(w->decoder, 0))) {
        if (give_back(w, last)) return -1;
        last = next;
    }
    if (!last) return 0;
    return display ? present(w, last) : give_back(w, last);
}

static int decode(struct worker *w, int eos, int64_t pts, bool display) {
    int rc;
    do {
        rc = w->decode(w->decoder, eos, 0, 0, pts);
        w->decode_result = rc;
        if (drain(w, display)) return -1;
    } while (rc == 1 || rc == 2 || rc == 3);
    return rc == 0 || rc == C703_CEDAR_NO_FRAME_BUFFER || rc == 5 ? 0 : failed(w, "decode", rc);
}

static int frame(struct worker *w, const uint8_t *data, size_t size, bool idr, uint64_t sender_ns, bool display) {
    if (!w->decoder) return failed(w, "no-decoder", 0);
    if (w->awaiting_idr && !idr) return 0;
    w->awaiting_idr = false;
    char *buffer = NULL, *ring = NULL;
    int room = 0, ring_room = 0;
    int rc = w->request_buffer(w->decoder, (int)size, &buffer, &room, &ring, &ring_room, 0);
    if (rc || !buffer || room < 0 || ring_room < 0 || (size_t)room + (size_t)ring_room < size)
        return failed(w, "request-buffer", rc);
    const size_t first = size < (size_t)room ? size : (size_t)room;
    memcpy(buffer, data, first);
    if (first < size) memcpy(ring, data + first, size - first);
    const int64_t pts = (int64_t)(sender_ns / 1000u);
    VideoStreamDataInfo input = {.pData = buffer, .nLength = (int)size, .nPts = pts, .nPcr = -1,
        .bIsFirstPart = 1, .bIsLastPart = 1, .bValid = 1};
    rc = w->submit(w->decoder, &input, 0);
    return rc ? failed(w, "submit", rc) : decode(w, 0, pts, display);
}

/* Wait for the next request, doing SHOW and HIDE meanwhile. False: rx368 is gone. */
static bool wait_request(struct worker *w) {
    for (;;) {
        struct pollfd fds[] = {{C703_CEDAR_SOCKET_FD, POLLIN, 0}, {C703_CEDAR_FRAME_FD, POLLIN, 0}};
        if (poll(fds, 2, -1) < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        if (fds[1].revents) {
            uint8_t order;
            const ssize_t n = recv(C703_CEDAR_FRAME_FD, &order, 1, MSG_DONTWAIT);
            if (!n) return false;
            if (n == 1) {
                w->wanted = order == LINK_SHOW;
                (void)layer_update(w); /* if it failed, the next picture reports it */
            }
            continue;                  /* HIDE goes before any picture waiting */
        }
        if (fds[0].revents) return true;
    }
}

int main(void) {
    static struct worker w = {.disp = -1};
    w.input = malloc(C703_SCREEN_MAX_BODY);
    int result = w.input ? load(&w) : failed(&w, "memory", 0);
    if (respond(&w, result, 0) || result) goto done;
    while (wait_request(&w)) {
        uint8_t header[C703_CEDAR_HEADER];
        if (c703_cedar_receive(C703_CEDAR_SOCKET_FD, header, sizeof(header))) break;
        const size_t size = c703_cedar_u32(header);
        const unsigned kind = header[4];
        if (kind == C703_CEDAR_STOP && !size) {
            close_decoder(&w, true);
            (void)respond(&w, 0, 0);
            goto done;
        }
        if (!size || size > C703_SCREEN_MAX_BODY || (kind != C703_SCREEN_CONFIG && kind != C703_SCREEN_FRAME) ||
            c703_cedar_receive(C703_CEDAR_SOCKET_FD, w.input, size)) { result = -1; break; }
        const uint32_t before = w.shown;
        result = kind == C703_SCREEN_CONFIG ?
            configure(&w, w.input, size, (header[6] & C703_CEDAR_PRESERVE_FRAME) != 0) :
            frame(&w, w.input, size, header[5] != 0, c703_cedar_u64(header + 8), !(header[6] & C703_CEDAR_DECODE_ONLY));
        if (respond(&w, result, w.shown - before) || result) break;
    }
done:
    close_decoder(&w, true);
    if (w.disp >= 0) close(w.disp);
    free(w.input);
    return result ? 1 : 0;
}
