/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_DASHBOARD_H
#define C703_DASHBOARD_H

#include "c703_view.h"
#include "c703_controls.h"

enum { C703_DASHBOARD_Y = 600 };
enum {
    C703_DASH_RPM = 1u << 0, C703_DASH_GEAR = 1u << 1, C703_DASH_FUEL = 1u << 2,
    C703_DASH_COOLANT = 1u << 3, C703_DASH_CRUISE = 1u << 4, C703_DASH_SPEED = 1u << 5,
};

struct c703_dashboard {
    unsigned valid;
    int rpm, gear, fuel_bars, coolant_c, cruise_mode, cruise_kmh, speed_kmh;
};

static inline bool c703_dashboard_content_fits(struct c703_rect r) {
    return r.x >= 0 && r.x < C703_VIEW_MAX_WIDTH && r.w > 0 && r.w <= C703_VIEW_MAX_WIDTH - r.x &&
           r.y >= 0 && r.y < C703_DASHBOARD_Y && r.h > 0 && r.h <= C703_DASHBOARD_Y - r.y;
}

/* The UI thread draws this after the projection and before foreground alerts.
 * All values come from the instrument. Zero in gear means neutral. */
bool c703_dashboard_draw(void *qt, void *painter, const struct c703_dashboard *data);
/* Reuse the caller's paint clock; no timer or animation state is allocated. */
bool c703_dashboard_qr_ready(void *qt, void *painter, struct c703_rect bounds, uint64_t now_ms);
bool c703_dashboard_qr_manual(void *qt, void *painter, struct c703_rect bounds,
                              bool requested, uint64_t now_ms);
bool c703_dashboard_control_notice(void *qt, void *painter, struct c703_rect bounds,
                                    enum c703_control_notice);

#endif
