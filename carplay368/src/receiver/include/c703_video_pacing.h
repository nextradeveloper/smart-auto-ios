/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_VIDEO_PACING_H
#define C703_VIDEO_PACING_H
#include <stdbool.h>
#include <stdint.h>

/* Compare elapsed sender/local time, never their unrelated clock epochs.
 * Publish valid decoded pictures below the recovery limit. A chain more
 * than 250 ms behind is discarded until transport drains the received
 * backlog, requests a new IDR, and supplies that reference picture. */
enum c703_video_action { C703_VIDEO_DRAW, C703_VIDEO_DECODE_ONLY, C703_VIDEO_DROP, C703_VIDEO_RESTART };
struct c703_video_pacing {
    int64_t offset, last_offset;
    uint64_t last_sender, lag, max_lag, baseline_rebases;
    bool clock, await_idr, request, drained;
};

/* Called only after the video socket and parser have no queued bytes and
 * the authenticated key-frame command was sent. A new timing baseline
 * cannot be selected by an old IDR still queued in the receiver. */
static inline void c703_video_drained(struct c703_video_pacing *p) {
    if (!p->await_idr) return;
    if (p->clock) {
        if (p->offset != p->last_offset) ++p->baseline_rebases;
        p->offset = p->last_offset;
    }
    p->lag = 0;
    p->request = false;
    p->drained = true;
}
static inline enum c703_video_action c703_video_pace(struct c703_video_pacing *p,
    bool idr, uint64_t sender_ns, uint64_t now_ms) {
    uint64_t lag = 0;
    if (sender_ns) {
        int64_t offset = (int64_t)now_ms - (int64_t)(sender_ns / 1000000u);
        if (!p->clock || sender_ns < p->last_sender || offset < p->offset) p->offset = offset;
        p->clock = true;
        p->last_sender = sender_ns;
        p->last_offset = offset;
        lag = (uint64_t)(offset - p->offset);
        if (lag > p->max_lag) p->max_lag = lag;
    }
    p->lag = lag;
    if (lag > 250u) {
        if (!p->await_idr || p->drained) p->request = true;
        p->await_idr = true;
        p->drained = false;
        return C703_VIDEO_DROP;
    }
    if (p->await_idr) {
        if (!p->drained || !idr) return C703_VIDEO_DROP;
        p->await_idr = false;
        p->request = false;
        p->drained = false;
        return C703_VIDEO_RESTART;
    }
    /* Vehicle samples lost roughly half the focus animation frames at
     * 80..250 ms of arrival jitter despite spare decoder CPU. Do not freeze
     * a healthy reference chain; the hard recovery path above still bounds
     * accumulated delay. */
    return C703_VIDEO_DRAW;
}
#endif
