/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_HID_QUEUE_H
#define C703_HID_QUEUE_H

#include "c703_hid.h"

struct c703_hid_queue;

/* One producer and one session consumer may run on different threads. The
 * queue starts without input ownership. Its fd is only for polling; consume
 * with next(). Join both users before free(). No video state is changed. */
struct c703_hid_queue *c703_hid_queue_new(void);
void c703_hid_queue_free(struct c703_hid_queue *);
int c703_hid_queue_fd(const struct c703_hid_queue *);

/* Giving input back atomically disables new pushes and discards every action
 * still in this queue. An action already returned by next() or sent to the
 * phone cannot be recalled. Taking input again does not restore old actions.
 * Return zero on success, -1 on a pipe error. */
int c703_hid_queue_control(struct c703_hid_queue *, bool owned);

/* Return 1 when queued, 0 when not owned, -1 on invalid action or pipe error.
 * Pushes never block. The existing pipe capacity is the queue capacity. */
int c703_hid_queue_push(struct c703_hid_queue *, enum c703_hid_action);
/* Matches c703_hid_source.next: one action (1), none (0), or failure (-1). */
int c703_hid_queue_next(void *, enum c703_hid_action *);

#endif
