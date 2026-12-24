/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_CEDAR_H
#define C703_CEDAR_H

#include "c703_screen.h"

struct c703_cedar;
/* Explicit native-worker selection. The caller retains frame_fd ownership.
 * One owner thread; input waits for that item's hardware-decode/publication result.
 * first_frame runs when a picture that is not black is ready to be shown, once
 * after the start and once after each c703_cedar_forget. */
struct c703_cedar *c703_cedar_new(const char *worker, int frame_fd, int cancel_fd,
                                  void (*first_frame)(void *, int, int), void *context);
int c703_cedar_input(void *, c703_screen_kind, bool idr, uint64_t sender_ns,
                      const uint8_t *, size_t);
/* Has there been such a picture? */
bool c703_cedar_seen(void *);
/* True once when nothing has moved for a moment and the decoder still keeps a
 * picture: only another one brings it out. */
bool c703_cedar_keyframe_requested(void *);
/* The pictures have ended: the last one goes from the screen. */
void c703_cedar_forget(struct c703_cedar *);
/* Hide immediately; bounded EOS grace, then terminate/reap a stuck worker. */
void c703_cedar_free(struct c703_cedar *);

#endif
