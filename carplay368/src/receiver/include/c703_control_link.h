/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_CONTROL_LINK_H
#define C703_CONTROL_LINK_H

#include "c703_controls.h"
#include "c703_theme_link.h"

/* Implemented by the platform input adapter, not by a paint callback.
 * capture has the same real OEM routing responsibility as c703_control_ops. */
struct c703_control_adapter {
    int (*start)(void *);
    int (*capture)(void *, bool take);
    void (*notice)(void *, enum c703_control_notice);
};

struct c703_control_link {
    struct c703_controls controls;
    struct c703_theme_link *video;
    struct c703_control_adapter adapter;
    void *context;
    int transport_error;
};

void c703_control_link_init(struct c703_control_link *, struct c703_theme_link *,
                            const struct c703_control_adapter *, void *context);
int c703_control_link_update(struct c703_control_link *, bool page_active,
                              bool menu_open, bool frame_visible);
bool c703_control_link_event(struct c703_control_link *, enum c703_control_key,
                              enum c703_control_phase);

#endif
