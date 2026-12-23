/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_CONTROLS_H
#define C703_CONTROLS_H

#include "c703_hid.h"

enum c703_control_key {
    C703_CONTROL_KEY_UP, C703_CONTROL_KEY_DOWN, C703_CONTROL_KEY_LEFT,
    C703_CONTROL_KEY_RIGHT, C703_CONTROL_KEY_OK, C703_CONTROL_KEY_COUNT
};

/* These are normalized hardware events, not samples of a cached key byte.
 * LONG must come from a confirmed hardware long event or proven down/up
 * timing. Repeated DOWN events never imply LONG. UP ends that same press. */
enum c703_control_phase { C703_CONTROL_DOWN, C703_CONTROL_UP, C703_CONTROL_LONG };
enum c703_control_mode { C703_CONTROL_OEM, C703_CONTROL_STARTING, C703_CONTROL_CARPLAY };
enum c703_control_notice { C703_CONTROL_CAPTURED, C703_CONTROL_RELEASED };
enum { C703_CONTROL_DOUBLE_TAP_MS = 350 };

struct c703_control_ops {
    int (*start)(void *context);
    /* take=true succeeds only after the platform adapter has installed its
     * real input-consumption route. Linux consumption and MCU vehicle-action
     * exclusion are distinct: the caller must report the implemented scope.
     * take=false synchronously restores OEM routing; it must preserve video. */
    int (*capture)(void *context, bool take);
    int (*hid)(void *context, enum c703_hid_action);
    int (*clear_hid)(void *context);
    void (*notice)(void *context, enum c703_control_notice);
};

/* Owned by one input/UI thread. All callbacks are supplied by the caller.
 * No callback is retried. last_error records the most recent operation. */
struct c703_controls {
    struct c703_control_ops ops;
    void *context;
    enum c703_control_mode mode;
    enum c703_control_key held;
    bool pressed, consumed, long_seen, start_eligible;
    bool page_active, menu_open, video_ready;
    bool tap_pending;
    enum c703_control_key tap_key;
    uint64_t now_ms, tap_deadline_ms;
    int last_error;
};

void c703_controls_init(struct c703_controls *, const struct c703_control_ops *, void *context);
int c703_controls_update(struct c703_controls *, bool page_active, bool menu_open, bool video_ready);
/* Request capture from an eligible projection page in OEM mode. Used by
 * RIGHT LONG and settings return; capture completes only with visible video.
 * Restoring input is a lifecycle action, never a synthetic hardware gesture. */
int c703_controls_request(struct c703_controls *);
/* Use monotonic event arrival times before dispatch; call again from the UI
 * frame loop after draining events to deliver an expired single UP/DOWN. */
void c703_controls_tick(struct c703_controls *, uint64_t now_ms);
/* Returns whether the OEM input adapter must consume this event. It must
 * honor the result for every phase, including the UP after control release.
 * DOWN/UP/LONG must be serialized for one five-way key at a time. RIGHT LONG
 * starts/takes input only with the projection page active and no OEM menu.
 * While owned, a fresh RIGHT LONG gives input back; while starting, it cancels
 * pending capture. Both preserve video. Repeating LONG within the same press
 * toggles once. UP LONG selects, DOWN LONG goes back; neither emits a short
 * direction. LEFT LONG has no binding. Physical OK restores OEM routing. */
bool c703_controls_event(struct c703_controls *, enum c703_control_key, enum c703_control_phase);
const char *c703_controls_notice_text(enum c703_control_notice);

#endif
