/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_CEDAR_H
#define C703_CEDAR_H

#include "c703_screen.h"

struct c703_cedar;
/* Explicit native-worker selection. The caller retains frame_fd ownership.
 * One owner thread; input waits for that item's hardware-decode/publication result.
 * first_frame runs after the worker actually publishes its first RGB32 frame. */
struct c703_cedar *c703_cedar_new(const char *worker, int frame_fd, int cancel_fd,
                                  void (*first_frame)(void *, int, int), void *context);
int c703_cedar_input(void *, c703_screen_kind, bool idr, uint64_t sender_ns,
                      const uint8_t *, size_t);
/* Session thread consumes one pending fresh-IDR request after overload. */
bool c703_cedar_keyframe_requested(void *);
/* Same owner thread, after transport drain and the key-frame command. */
void c703_cedar_caught_up(void *);
/* Hide immediately; bounded EOS grace, then terminate/reap a stuck worker. */
void c703_cedar_free(struct c703_cedar *);

#endif
