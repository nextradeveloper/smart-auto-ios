/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* What the rider sees and presses, from zt_keyd (TCP 7790, read only). */
#ifndef DASH368_H
#define DASH368_H
#include "c703_hid_queue.h"
#include <stdatomic.h>

enum { DASH_KEYS = 8 };   /* MOD SET OK BACK J1 J2 J3 J4 */

struct dash {
    /* settings */
    int page;                                  /* the MODE of the dash's Connection page */
    enum c703_hid_action action[DASH_KEYS][2]; /* [key][0 short, 1 long] */
    int port;
    /* state */
    atomic_bool visible, connected;
    atomic_int entered;                        /* counts the times the page was opened */
    /* On the reader's thread: at once when the page changes, and again every second. */
    void (*changed)(void *, bool visible);
    void *context;
    struct c703_hid_queue *keys;
};

void dash_defaults(struct dash *);
/* "SET SHORT next": what a press does; "none" takes one out. */
bool dash_map(struct dash *, const char *text);
/* One line from zt_keyd. */
void dash_line(struct dash *, const char *line);
/* Reads until stop_fd is readable. Hidden whenever zt_keyd is not there, so
 * that the speed can never be covered on a page nobody told us about. */
void dash_run(struct dash *, int stop_fd);

#endif
