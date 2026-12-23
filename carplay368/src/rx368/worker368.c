/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* worker368: H.264 in, a picture on the dash's display out, in a process of its own.
 *
 * It uses the dash's own decoder libraries, so it is linked against the dash's
 * glibc, while rx368 is static. The decoder calls and the protocol on
 * descriptor 3 are those of cedar_worker.c in evoking6/zontes-carplay (GPL-3.0);
 * the display side is new. The decoder writes YUV and a free channel of the display
 * takes only RGB, so each picture is converted into memory of this process, and that
 * is what the display is given. The Launcher is not touched.
 *
 * A picture stays on the screen until the phone sends another, and CarPlay sends
 * one only when something changes. So the last one is kept, and "show" puts it back
 * without waiting for the phone. */
#define _GNU_SOURCE
#include "c703_cedar_protocol.h"
#include "c703_cedar_vendor.h"
#include "c703_ram_log.h"
#include "c703_screen.h"
#include "disp368.h"
#include "link368.h"
#include "pixels368.h"

#include <dlfcn.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

/* No crt1.o of the dash's glibc is at hand, so the start code is here. */
__asm__(".global _start\n_start:\nmov x5, x0\nldr x1, [sp]\nadd x2, sp, #8\nmov x6, sp\n"
        "mov x3, xzr\nmov x4, xzr\nadrp x0, main\nadd x0, x0, :lo12:main\n"
        "bl __libc_start_main\nbrk #0\n");

enum { FORMAT_YUV420P = 1, FORMAT_YV12 = 4, FORMAT_NV21 = 5, FORMAT_NV12 = 6 };
/* A new picture takes effect at the next refresh; until then the display still reads the
 * one before it, so that one is not written to for a little longer than a refresh. */
enum { BUFFERS = 3, REFRESH_MS = 20 };
/* How often to look whether the place on the display is still right while nothing moves. */
enum { CHECK_MS = 500 };
enum { SETTINGS_MAX = 1024 };     /* libawh264 copies them into 1024 bytes */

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
    uint8_t *input, settings[SETTINGS_MAX];
    size_t settings_size;

    int disp;
    struct disp_rect area;
    struct disp_memory memory[BUFFERS];
    uint64_t left_ms[BUFFERS + 1];/* when the display was told to show another */
    int newest, on_screen;        /* buffers, or -1; BUFFERS: one freed here, of a former size */
    struct disp_layer layer;      /* on the screen, if on_screen is not -1 */
    bool wanted;
    uint64_t wanted_ms;           /* when rx368 last said SHOW */
    enum disp_answer place;

    const char *measure_file;     /* rx368 probe: NULL otherwise */
    struct measure measure;
    uint64_t started_us, decode_us, colours_us;

    uint32_t shown;
    int width, height, decode_result, result;
    bool awaiting_idr, noted;     /* noted: the error file may have something in it */
    const char *stage;
};

static uint64_t now_us(void) {
    struct timespec t;
    (void)clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000000u + (uint64_t)t.tv_nsec / 1000u;
}

static uint64_t now_ms(void) { return now_us() / 1000u; }

static void note(struct worker *w, const char *stage) {
    char line[512];
    const int n = snprintf(line, sizeof(line),
        "{\"stage\":\"%s\",\"result\":%d,\"decode_result\":%d,\"width\":%d,\"height\":%d,\"shown\":%u}\n",
        stage, w->result, w->decode_result, w->width, w->height, w->shown);
    (void)c703_ram_log_write(C703_RAM_LOG_CEDAR, line, (size_t)n);
    w->noted = true;
}

static int failed(struct worker *w, const char *stage, int result) {
    w->stage = stage;
    w->result = result;
    return -1;
}

static int respond(struct worker *w, int status, uint32_t count) {
    if (status) note(w, w->stage ? w->stage : "start");
    uint8_t reply[C703_CEDAR_REPLY] = {0};
    c703_cedar_put32(reply, status ? 1u : 0u);
    c703_cedar_put32(reply + 4, (uint32_t)w->width);
    c703_cedar_put32(reply + 8, (uint32_t)w->height);
    c703_cedar_put32(reply + 12, count);
    return c703_cedar_send(C703_CEDAR_SOCKET_FD, reply, sizeof(reply));
}

/* ---- the layer ---- */

static void layer_off(struct worker *w) {
    if (w->on_screen < 0) return;
    disp_off(w->disp, &w->layer);
    w->left_ms[w->on_screen] = now_ms();
    w->on_screen = -1;
}

/* What rx368 said last. False: it is gone. */
static bool orders(struct worker *w) {
    char text[64];
    ssize_t n;
    while ((n = recv(C703_CEDAR_FRAME_FD, text, sizeof(text), MSG_DONTWAIT)) > 0 || (n < 0 && errno == EINTR)) {
        if (n < 0) continue;
        w->wanted = text[n - 1] == LINK_SHOW;
        w->wanted_ms = now_ms();
    }
    if (!n) w->wanted = false;
    if (w->wanted && now_ms() - w->wanted_ms > LINK_HOLDS_MS) w->wanted = false;
    return n != 0;
}

/* Put the newest picture on the screen, or take it off, as asked. */
static int layer_update(struct worker *w) {
    if (!w->wanted || w->newest < 0) {
        layer_off(w);
        return 0;
    }
    struct disp_place place;
    const enum disp_answer answer = disp_find_place(w->disp, &w->area, w->on_screen < 0 ? NULL : &w->layer, &place);
    if (answer == DISP_SILENT) return failed(w, "display", 0);
    if (answer != DISP_OK) {           /* tried again at the next picture or check */
        if (answer != w->place) note(w, disp_answer_name(answer));
        w->place = answer;
        layer_off(w);
        return 0;
    }
    w->place = DISP_OK;
    if (w->on_screen >= 0 && w->layer.channel != place.channel) layer_off(w);
    if (w->on_screen == w->newest && w->layer.zorder == place.zorder) return 0;
    struct disp_layer next = disp_picture(&w->memory[w->newest], &place, &w->area);
    if (w->on_screen < 0 && !disp_note(&next)) return failed(w, "layer-file", 0);
    __asm__ volatile("dsb st" ::: "memory");   /* the picture is in memory before the display is told */
    const bool on = disp_put(w->disp, &next);
    if (w->on_screen >= 0) w->left_ms[w->on_screen] = now_ms();
    w->on_screen = w->newest;
    w->layer = next;
    if (!on) {
        layer_off(w);
        return failed(w, "set-layer", 0);
    }
    if (w->noted) (void)unlink(C703_RAM_LOG_CEDAR); /* what went wrong before is over */
    w->noted = false;
    return 0;
}

/* ---- a picture ---- */

static bool memory_for(struct worker *w, int width, int height) {
    const struct disp_memory *last = &w->memory[BUFFERS - 1];
    if (last->pixels && last->width == width && last->height == height) return true;
    w->width = width;
    w->height = height;
    w->newest = -1;
    if (w->on_screen >= 0) w->on_screen = BUFFERS;  /* the kernel keeps the one it shows */
    for (unsigned i = 0; i < BUFFERS; ++i) {
        disp_memory_free(&w->memory[i]);
        w->left_ms[i] = 0;
        if (!disp_memory_new(&w->memory[i], width, height)) return false;
    }
    return true;
}

static unsigned sum(unsigned hash, const uint8_t *row, int stride, int step, int width, int height) {
    for (int y = 0; y < height; ++y, row += stride)
        for (int x = 0; x < width; ++x) hash = (hash ^ row[x * step]) * 16777619u;
    return hash;
}

/* Said by the probe: is it the picture that was encoded, and is there time for thirty a second? */
static void measure(struct worker *w, const VideoPicture *p, const struct yuv_picture *yuv, uint64_t decoded_us) {
    struct measure *m = &w->measure;
    w->colours_us += now_us() - decoded_us;
    w->decode_us += decoded_us - w->started_us;
    const int cw = (yuv->width + 1) / 2, ch = (yuv->height + 1) / 2;
    unsigned hash = sum(2166136261u, yuv->y, yuv->y_stride, 1, yuv->width, yuv->height);
    hash = sum(hash, yuv->u, yuv->c_stride, yuv->c_step, cw, ch);
    *m = (struct measure){yuv->width, yuv->height, p->ePixelFormat, p->nLineStride, p->nHeight, p->nLeftOffset, p->nTopOffset,
        p->matrix_coeffs, p->video_full_range_flag, m->pictures + 1, sum(hash, yuv->v, yuv->c_stride, yuv->c_step, cw, ch), 0, 0};
    m->decode_us = (unsigned)(w->decode_us / m->pictures);
    m->colours_us = (unsigned)(w->colours_us / m->pictures);
    (void)c703_ram_log_write(w->measure_file, m, sizeof(*m));
}

static int convert(struct worker *w, const VideoPicture *p) {
    const uint64_t decoded_us = now_us();
    const int left = p->nLeftOffset, top = p->nTopOffset, stride = p->nLineStride, rows = (p->nHeight + 1) / 2;
    const int width = p->nRightOffset - left, height = p->nBottomOffset - top;
    if (left < 0 || top < 0 || width <= 0 || height <= 0 || width > 1920 || height > 1088 ||
        p->nRightOffset > p->nWidth || p->nBottomOffset > p->nHeight || stride < p->nWidth || !p->pData0 ||
        !p->pData1 || p->b10BitPicFlag || p->bEnableAfbcFlag) return failed(w, "picture", p->ePixelFormat);
    const bool planar = p->ePixelFormat == FORMAT_YUV420P || p->ePixelFormat == FORMAT_YV12;
    if ((!planar && p->ePixelFormat != FORMAT_NV21 && p->ePixelFormat != FORMAT_NV12) || (planar && !p->pData2))
        return failed(w, "pixel-format", p->ePixelFormat);
    if (!memory_for(w, width, height)) return failed(w, "memory", 0);

    /* The decoder's memory is cached, and what the video engine wrote is not in the cache. */
    const struct c703_cedar_memops *memops = w->config.memops;
    memops->flush_cache(p->pData0, stride * p->nHeight);
    const int c_stride = planar ? stride / 2 : stride;
    memops->flush_cache(p->pData1, c_stride * rows);
    if (planar) memops->flush_cache(p->pData2, c_stride * rows);
    const uint8_t *first = (const uint8_t *)p->pData1, *second = planar ? (const uint8_t *)p->pData2 : first + 1;
    const bool u_first = p->ePixelFormat == FORMAT_YUV420P || p->ePixelFormat == FORMAT_NV12;
    const size_t c_offset = (size_t)(top / 2) * (size_t)c_stride + (size_t)(planar ? left / 2 : left / 2 * 2);
    const struct yuv_picture yuv = {
        .y = (const uint8_t *)p->pData0 + (size_t)top * (size_t)stride + (size_t)left,
        .u = (u_first ? first : second) + c_offset, .v = (u_first ? second : first) + c_offset,
        .y_stride = stride, .c_stride = c_stride, .c_step = planar ? 1 : 2, .width = width, .height = height,
        .bt709 = p->matrix_coeffs == 1, .full_range = p->video_full_range_flag != 0,
    };
    const int next = (w->newest + 1) % BUFFERS;
    const uint64_t now = now_ms(), free_ms = w->left_ms[next] + REFRESH_MS;
    if (w->left_ms[next] && now < free_ms) (void)poll(NULL, 0, (int)(free_ms - now));
    pixels_bgra(w->memory[next].pixels, w->memory[next].stride, &yuv);
    w->newest = next;
    if (w->measure_file) measure(w, p, &yuv, decoded_us);
    return 0;
}

static int give_back(struct worker *w, VideoPicture *p) {
    const int rc = p ? w->give_back(w->decoder, p) : 0;
    return rc ? failed(w, "return-picture", rc) : 0;
}

static int present(struct worker *w, VideoPicture *p) {
    const int converted = convert(w, p);
    if (give_back(w, p) || converted) return -1;
    (void)orders(w);                   /* a HIDE that came during the decoding goes first */
    if (layer_update(w)) return -1;
    if (w->on_screen >= 0 || !w->wanted) ++w->shown;
    return 0;
}

/* ---- the decoder ---- */

static void close_decoder(struct worker *w) {
    if (w->decoder) w->destroy(w->decoder);
    w->decoder = NULL;
    w->settings_size = 0;
}

static void forget_picture(struct worker *w) {
    w->newest = -1;
    layer_off(w);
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
    if (w->disp < 0 || disp_get(w->disp, DISP_FIRST_UI, 0, &probe) != 1) return failed(w, "display", w->disp);
    const char *area = getenv(AREA_ENV);
    if (!area || sscanf(area, "%d,%d,%d,%d", &w->area.x, &w->area.y, &w->area.w, &w->area.h) != 4 ||
        w->area.x < 0 || w->area.y < 0 || w->area.w <= 0 || w->area.h <= 0) return failed(w, "area", 0);
    return 0;
}

static int configure(struct worker *w, const uint8_t *data, size_t size, bool keep) {
    if (size > SETTINGS_MAX) return failed(w, "config-size", (int)size);
    w->awaiting_idr = true;
    /* The phone says the same settings again with most whole pictures; the decoder stays. */
    if (keep && w->decoder && size == w->settings_size && !memcmp(data, w->settings, size)) return 0;
    if (!keep) forget_picture(w);
    close_decoder(w);
    w->decoder = w->create();
    if (!w->decoder) return failed(w, "create", 0);
    VideoStreamInfo info = {.eCodecFormat = 0x115, .nCodecSpecificDataLen = (int)size,
        .pCodecSpecificData = (char *)data, .bIsFramePackage = 1};
    w->config = (VConfig){.eOutputPixelFormat = FORMAT_YUV420P, .bIsFullFramePerPiece = 1};
    const int rc = w->initialize(w->decoder, &info, &w->config);
    if (rc) return failed(w, "configure", rc);
    if (!w->config.memops) return failed(w, "memops", 0);
    memcpy(w->settings, data, size);
    w->settings_size = size;
    return 0;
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
    w->started_us = now_us();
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

/* Wait for the next request, keeping the layer right meanwhile. False: rx368 is gone. */
static bool wait_request(struct worker *w) {
    for (;;) {
        struct pollfd fds[] = {{C703_CEDAR_SOCKET_FD, POLLIN, 0}, {C703_CEDAR_FRAME_FD, POLLIN, 0}};
        const int n = poll(fds, 2, w->wanted ? CHECK_MS : -1);
        if (n < 0 && errno != EINTR) return false;
        if (n < 0) continue;
        if (!n || fds[1].revents) {
            const bool there = orders(w);
            (void)layer_update(w);     /* if it failed, the next picture reports it */
            if (!there) return false;
            continue;                  /* HIDE goes before any picture waiting */
        }
        if (fds[0].revents) return true;
    }
}

int main(void) {
    static struct worker w = {.disp = -1, .newest = -1, .on_screen = -1, .noted = true};
    w.measure_file = getenv(MEASURE_ENV);
    w.input = malloc(C703_SCREEN_MAX_BODY);
    int result = w.input ? load(&w) : failed(&w, "memory", 0);
    if (respond(&w, result, 0) || result) goto done;
    while (wait_request(&w)) {
        uint8_t header[C703_CEDAR_HEADER];
        if (c703_cedar_receive(C703_CEDAR_SOCKET_FD, header, sizeof(header))) break;
        const size_t size = c703_cedar_u32(header);
        const unsigned kind = header[4];
        if (kind == C703_CEDAR_STOP && !size) {
            forget_picture(&w);
            close_decoder(&w);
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
    forget_picture(&w);                /* first, whatever the decoder does */
    close_decoder(&w);
    for (unsigned i = 0; i < BUFFERS; ++i) disp_memory_free(&w.memory[i]);
    if (w.disp >= 0) close(w.disp);
    free(w.input);
    return result ? 1 : 0;
}
