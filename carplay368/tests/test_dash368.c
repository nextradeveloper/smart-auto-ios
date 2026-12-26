/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* cc -Isrc/receiver/include -Isrc/rx368 tests/test_dash368.c src/rx368/dash368.c src/receiver/src/hid_queue.c -lpthread */
#define _GNU_SOURCE
#undef NDEBUG
#include "dash368.h"
#include <assert.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>
static int changes;
static void changed(void *c, bool v) { (void)c; (void)v; ++changes; }
static enum c703_hid_action got(struct dash *d) {
    enum c703_hid_action a = C703_HID_NONE;
    assert(c703_hid_queue_next(d->keys, &a) >= 0);
    return a;
}
static void ms(int n) { const struct timespec t = {n / 1000, n % 1000 * 1000000L}; (void)nanosleep(&t, NULL); }

/* A bike with MOD and SET alone: SET twice goes back, until an OK or BACK is heard. */
static void two_buttons(void) {
    static const char file[] = "/tmp/test_dash368.buttons";
    struct dash d;
    (void)unlink(file);
    dash_defaults(&d);
    d.others_file = file;
    d.keys = c703_hid_queue_new();
    dash_line(&d, "MODE 4");
    dash_line(&d, "KEY SET SHORT");
    assert(got(&d) == C703_HID_NONE && dash_wait(&d, 1000) <= 350);     /* it may be pressed again */
    dash_line(&d, "KEY SET SHORT"); assert(got(&d) == C703_HID_BACK && got(&d) == C703_HID_NONE);
    dash_line(&d, "KEY SET SHORT");
    ms(400);
    assert(dash_wait(&d, 1000) == 1000 && got(&d) == C703_HID_SELECT);
    dash_line(&d, "KEY SET SHORT"); ms(400);
    dash_line(&d, "KEY SET SHORT"); assert(got(&d) == C703_HID_SELECT && got(&d) == C703_HID_NONE);     /* too slow */
    dash_line(&d, "KEY MOD SHORT"); assert(got(&d) == C703_HID_SELECT && got(&d) == C703_HID_NEXT);
    dash_line(&d, "KEY SET SHORT");
    dash_line(&d, "MODE 1"); dash_line(&d, "MODE 4"); ms(400);
    assert(dash_wait(&d, 1000) == 1000 && got(&d) == C703_HID_NONE);    /* the page was left */
    assert(access(file, F_OK));
    dash_line(&d, "KEY BACK SHORT"); assert(got(&d) == C703_HID_BACK && !access(file, F_OK));
    dash_line(&d, "KEY SET SHORT"); assert(got(&d) == C703_HID_SELECT);  /* at once from now on */
    assert(dash_map(&d, "SET DOUBLE home"));                             /* but the owner's wish stays */
    dash_line(&d, "KEY SET SHORT"); dash_line(&d, "KEY SET SHORT"); assert(got(&d) == C703_HID_HOME);
    (void)unlink(file);
}

/* The app's Lock Screen remote takes the names of buttons the bike does not have (DashRemoteKeys): each press
 * does its own thing at once, however fast, and the rider's own buttons stay as they were. */
static void remote(bool joystick) {
    static const enum c703_hid_action want[] = {C703_HID_SELECT, C703_HID_PREVIOUS, C703_HID_NEXT, C703_HID_BACK, C703_HID_HOME, C703_HID_SIRI};
    static const char *const words[] = {"select", "previous", "next", "back", "home", "siri"};
    static const char *const names[2][3] = {{"J1", "J2", "J3"}, {"MOD", "SET", "BACK"}};
    struct dash d;
    char text[32];
    dash_defaults(&d);
    d.keys = c703_hid_queue_new();
    for (int i = 0; i < 6; ++i) {
        (void)snprintf(text, sizeof text, "%s %s %s", names[joystick][i / 2], i % 2 ? "LONG" : "SHORT", words[i]);
        assert(dash_map(&d, text));
        (void)snprintf(text, sizeof text, "%s DOUBLE none", names[joystick][i / 2]);
        assert(dash_map(&d, text));
    }
    dash_line(&d, "MODE 4");
    for (int i = 0; i < 6; ++i) {
        (void)snprintf(text, sizeof text, "KEY %s %s", names[joystick][i / 2], i % 2 ? "LONG" : "SHORT");
        dash_line(&d, text); assert(got(&d) == want[i] && got(&d) == C703_HID_NONE);
        dash_line(&d, text); dash_line(&d, text); assert(got(&d) == want[i] && got(&d) == want[i] && got(&d) == C703_HID_NONE);
    }
    dash_line(&d, "KEY OK SHORT"); assert(got(&d) == C703_HID_SELECT);
    if (!joystick) { dash_line(&d, "KEY MOD SHORT"); assert(got(&d) == C703_HID_NEXT); }
    dash_line(&d, "MODE 1");
    dash_line(&d, "KEY J1 SHORT"); dash_line(&d, "KEY MOD SHORT"); assert(got(&d) == C703_HID_NONE);    /* another page */
}

int main(void) {
    two_buttons();
    remote(false);
    remote(true);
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
    dash_line(&d, "KEY SET SHORT"); assert(got(&d) == C703_HID_SELECT);
    dash_line(&d, "KEY SET LONG"); assert(got(&d) == C703_HID_NONE);    /* the dash opens its own menu */
    dash_line(&d, "KEY MOD SHORT"); assert(got(&d) == C703_HID_NEXT);
    dash_line(&d, "KEY MOD LONG"); assert(got(&d) == C703_HID_PREVIOUS);
    assert(!d.joystick); dash_line(&d, "JOY 00"); assert(d.joystick);    /* the ETC dash's, whatever is pushed */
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
