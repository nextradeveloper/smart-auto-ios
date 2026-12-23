/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* cc -Isrc/receiver/include -Isrc/rx368 tests/test_dash368.c src/rx368/dash368.c src/receiver/src/hid_queue.c -lpthread */
#undef NDEBUG
#include "dash368.h"
#include <assert.h>
#include <stdio.h>
static int changes;
static void changed(void *c, bool v) { (void)c; (void)v; ++changes; }
static enum c703_hid_action got(struct dash *d) {
    enum c703_hid_action a = C703_HID_NONE;
    assert(c703_hid_queue_next(d->keys, &a) >= 0);
    return a;
}
int main(void) {
    struct dash d;
    dash_defaults(&d);
    d.keys = c703_hid_queue_new();
    d.changed = changed;
    dash_line(&d, "KEY OK SHORT");
    assert(got(&d) == C703_HID_NONE);              /* not on the page */
    dash_line(&d, "MODE 4");
    assert(d.visible && changes == 1 && d.entered == 1);
    dash_line(&d, "KEY OK SHORT"); assert(got(&d) == C703_HID_SELECT);
    dash_line(&d, "KEY OK LONG"); assert(got(&d) == C703_HID_BACK);
    dash_line(&d, "KEY SET SHORT"); assert(got(&d) == C703_HID_NEXT);
    dash_line(&d, "KEY MOD SHORT"); assert(got(&d) == C703_HID_NONE);   /* the dash's own */
    dash_line(&d, "KEY J1 SHORT"); assert(got(&d) == C703_HID_NONE);    /* not taught */
    assert(dash_map(&d, "J1 SHORT up"));
    dash_line(&d, "KEY J1 SHORT"); assert(got(&d) == C703_HID_UP);
    dash_line(&d, "KEY OK SHORT");
    dash_line(&d, "MODE 1");
    assert(!d.visible && changes == 2 && got(&d) == C703_HID_NONE);     /* and a press waiting is dropped */
    dash_line(&d, "MODE 4"); dash_line(&d, "MODE 4");
    assert(changes == 3 && d.entered == 2);
    for (int m = 14; m <= 18; ++m) { dash_line(&d, "MODE 4"); char l[16]; (void)snprintf(l, sizeof l, "MODE %d", m); dash_line(&d, l); assert(!d.visible); }
    dash_line(&d, "MODE 4"); dash_line(&d, "STATUS searching"); assert(!d.visible);
    dash_line(&d, "MODE 4"); dash_line(&d, "STATUS ready"); assert(d.visible);
    dash_line(&d, "TURN left"); dash_line(&d, ""); dash_line(&d, "KEY"); dash_line(&d, "KEY OKOKOKOKOK SHORT"); assert(d.visible);
    assert(!dash_map(&d, "OK SHORT fly") && !dash_map(&d, "OK") && !dash_map(&d, "XX SHORT up"));
    puts("test_dash368 passed");
}
