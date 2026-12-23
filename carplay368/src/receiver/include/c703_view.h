/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_VIEW_H
#define C703_VIEW_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdatomic.h>
#include "c703_yuv.h"

enum {
    C703_VIEW_MAX_WIDTH = 1280, C703_VIEW_MAX_HEIGHT = 720,
    C703_VIEW_MAX_BYTES = C703_VIEW_MAX_WIDTH * C703_VIEW_MAX_HEIGHT * 4,
    C703_VIEW_STALE_MS = 500
};

struct c703_rect { int x, y, w, h; };

/* Supply reusable, word-aligned storage for one native Qt RGB32 frame. A
 * producer can update the mailbox but never call into Qt. The paint path
 * never waits for the producer: while busy it leaves the OEM frame visible.
 * Callers must quiesce producer and renderer before destroying the view. */
struct c703_view {
    atomic_bool busy;
    _Atomic uint64_t active_generation;
    uint8_t *pixels;
    size_t capacity;
    int width, height, stride;
    uint64_t next_generation, frame_generation, last_ms;
};

int c703_view_init(struct c703_view *v, void *rgb32_storage, size_t capacity);
/* Start on a single control thread for each new authenticated stream. Stop
 * invalidates the matching generation on the next paint; a draw already
 * underway may finish. An older disconnect cannot stop a newer stream. */
uint64_t c703_view_start(struct c703_view *v);
void c703_view_stop(struct c703_view *v, uint64_t generation);
/* Monotonic arrival time, identical clock on the producer and paint threads.
 * Returns 1 if copied, 0 if busy/stale, or -1 for invalid geometry.
 * Caller provides at least stride*height bytes, native opaque RGB32. */
int c703_view_frame(struct c703_view *v, uint64_t generation, uint64_t now_ms,
                    const void *pixels, size_t size, int width, int height, int stride);

/* Qt 5 public class ABI. Resolve at setup, never lazily on the paint thread. */
enum { C703_QT_IMAGE_RGB32 = 4 };
union c703_qt_image { max_align_t alignment; uint8_t bytes[128]; };

struct c703_qt_view {
    void (*construct)(void *, const uint8_t *, int, int, int, int, void (*)(void *), void *);
    void (*destroy)(void *);
    bool (*is_null)(const void *);
    bool (*is_active)(const void *);
    void (*draw)(void *, const void *, const void *, const void *, unsigned);
    void (*save)(void *);
    void (*restore)(void *);
    void (*opacity)(void *, double);
    void (*fill)(void *, const void *, const void *);
    _Alignas(max_align_t) uint8_t black[64];
    bool replace_background;
    /* Direct YUV rendering uses the current Qt GL target. NULL frame means
     * redraw the textures already uploaded by this same active bridge. */
    bool (*draw_yuv)(void *painter, struct c703_rect content, const struct c703_yuv *frame);
};

int c703_view_qt_load(struct c703_qt_view *qt, void *loaded_libqt5gui);

bool c703_view_frame_size(int width, int height, int stride, size_t capacity);
/* Draw a constructed QImage using the OEM clip and transform. */
bool c703_view_draw_image(const struct c703_qt_view *, void *painter,
                          struct c703_rect content, const void *image, int width, int height);
/* Draw a borrowed native RGB32 frame using the OEM clip and transform. */
bool c703_view_draw_rgb32(const struct c703_qt_view *, void *painter,
                          struct c703_rect content, const void *pixels, size_t size,
                          int width, int height, int stride);

/* Paint inside an OEM-approved content region with the OEM transform and
 * clip. The host must reserve its gauges, warnings, telltales and controls,
 * and suppress drawing on vital overlays or non-CarPlay pages. Returns false
 * and draws nothing on first-frame wait, inactive theme, lost/stale stream
 * or a locked buffer. Call before any foreground radar/vehicle alerts. */
bool c703_view_paint(struct c703_view *v, const struct c703_qt_view *qt,
                     void *painter, bool theme_active, uint64_t now_ms,
                     struct c703_rect content);

#endif
