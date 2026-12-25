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
    enum c703_hid_action action[DASH_KEYS][3]; /* [key][0 short, 1 long, 2 twice] */
    bool spare;                                /* SET twice goes back only on a bike without OK and BACK */
    const char *others_file;                   /* it exists once one of those has been pressed */
    int port;
    /* state */
    atomic_bool visible, connected;
    atomic_bool joystick;                      /* zt_keyd tells of one: the Launcher is one of the ETC dash's */
    atomic_int entered;                        /* counts the times the page was opened */
    bool others;
    int waiting;                               /* the key pressed once that may be pressed again; -1: none */
    uint64_t waits_until;
    /* On the reader's thread: at once when the page changes, and again every second. */
    void (*changed)(void *, bool visible);
    void *context;
    struct c703_hid_queue *keys;
};

void dash_defaults(struct dash *);
/* "SET SHORT next": what a press does, SHORT, LONG or DOUBLE; "none" takes one out. A key with
 * something for DOUBLE answers a single press a moment later, any other at once. */
bool dash_map(struct dash *, const char *text);
/* One line from zt_keyd. */
void dash_line(struct dash *, const char *line);
/* A press that nothing followed in time; how many ms until it is one, or `most`. */
int dash_wait(struct dash *, int most);
/* Reads until stop_fd is readable. Hidden whenever zt_keyd is not there, so
 * that the speed can never be covered on a page nobody told us about. */
void dash_run(struct dash *, int stop_fd);

#endif
