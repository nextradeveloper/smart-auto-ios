/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_FRAME_BRIDGE_H
#define C703_FRAME_BRIDGE_H

#include "c703_view.h"

/* One producer and one renderer receive separate descriptions of one sealed
 * anonymous Linux file. Allocate a fresh bridge for every theme entry. Both
 * map ownership metadata read/write; only the producer changes pixels. */
struct c703_frame_bridge;
int c703_frame_bridge_create(int *writer, int *reader);
struct c703_frame_bridge *c703_frame_bridge_open(int fd, bool writer);
void c703_frame_bridge_close(struct c703_frame_bridge *);

/* These calls exchange three owned slots and never wait for the other process.
 * They retain only the latest completed frame, not a playback queue. The reader retains the last
 * complete frame across static periods and concurrent writes until hide or
 * teardown. Only the writer may hide or publish. It serializes those calls. */
void c703_frame_bridge_hide(struct c703_frame_bridge *);
/* Committed video exists independently of whether this Qt paint covers it. */
bool c703_frame_bridge_available(const struct c703_frame_bridge *);
int c703_frame_bridge_publish(struct c703_frame_bridge *, uint64_t now_ms,
                               const void *, size_t size, int width, int height, int stride);
int c703_frame_bridge_publish_yuv(struct c703_frame_bridge *, uint64_t now_ms,
                                  const struct c703_yuv *);
bool c703_frame_bridge_paint(struct c703_frame_bridge *, const struct c703_qt_view *, void *painter,
                              bool theme_active, uint64_t now_ms, struct c703_rect content);

#endif
