/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_THEME_H
#define C703_THEME_H

#include "c703_view.h"

struct c703_frame_bridge;

/* A theme owner is zero-initialized and accessed only on the UI thread.
 * Enter hands two descriptors to the receiver launcher. That launcher
 * transfers them to its child and closes its copies. The projection worker
 * runs c703_projection_run with those descriptors. Leave drops the frame
 * immediately and closes the control pipe to wake that worker. */
struct c703_theme {
    struct c703_frame_bridge *frames;
    int cancel;
};

int c703_theme_enter(struct c703_theme *, int *frame_writer, int *stop_reader);
void c703_theme_leave(struct c703_theme *);
bool c703_theme_paint(struct c703_theme *, const struct c703_qt_view *, void *painter,
                       uint64_t now_ms, struct c703_rect content);

#endif
