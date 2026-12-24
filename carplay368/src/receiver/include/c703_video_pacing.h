/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_VIDEO_PACING_H
#define C703_VIDEO_PACING_H
#include <stdbool.h>
#include <stdint.h>

/* How late a picture is: the time since the phone made it, less the least such
 * time of the last seconds, since the two clocks have nothing to do with each
 * other. When the pictures come faster than they can be shown, a late one is
 * only decoded, and some are shown all the same. None is ever thrown away:
 * the next ones are made from it. */
enum { C703_VIDEO_LATE_MS = 100, C703_VIDEO_SHOW_MS = 66, C703_VIDEO_WINDOW_MS = 5000 };
struct c703_video_pacing {
    int64_t least[2];                       /* of this window and the one before */
    uint64_t window_ms, shown_ms, lag, max_lag;
    bool clock;
};

static inline bool c703_video_late(struct c703_video_pacing *p, uint64_t sender_ns, uint64_t now_ms) {
    p->lag = 0;
    if (sender_ns) {
        const int64_t offset = (int64_t)now_ms - (int64_t)(sender_ns / 1000000u);
        if (!p->clock) p->least[1] = offset;
        if (!p->clock || now_ms - p->window_ms >= C703_VIDEO_WINDOW_MS) {
            if (p->clock) p->least[1] = p->least[0];
            p->least[0] = offset;
            p->window_ms = now_ms;
            p->clock = true;
        }
        if (offset < p->least[0]) p->least[0] = offset;
        p->lag = (uint64_t)(offset - (p->least[0] < p->least[1] ? p->least[0] : p->least[1]));
        if (p->lag > p->max_lag) p->max_lag = p->lag;
    }
    if (p->lag > C703_VIDEO_LATE_MS && now_ms - p->shown_ms < C703_VIDEO_SHOW_MS) return true;
    p->shown_ms = now_ms;
    return false;
}
#endif
