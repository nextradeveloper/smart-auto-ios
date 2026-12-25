/* SPDX-License-Identifier: AGPL-3.0-or-later */
#define _GNU_SOURCE
#include "dash368.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

enum { QUIET_MS = 12000, RETRY_MS = 2000, AGAIN_MS = 1000, TWICE_MS = 350 }; /* zt_keyd says ALIVE every 5 s */
enum { SET = 1 };                 /* its place in key_names */

static const char *const key_names[DASH_KEYS] = {"MOD", "SET", "OK", "BACK", "J1", "J2", "J3", "J4"};
static const char *const action_names[C703_HID_ACTION_COUNT] = {
    "none", "select", "previous", "next", "back", "home", "up", "down", "left", "right", "siri"
};

void dash_defaults(struct dash *d) {
    memset(d, 0, sizeof(*d));
    d->page = 4;
    d->port = 7790;
    d->waiting = -1;
    (void)dash_map(d, "MOD SHORT next");
    (void)dash_map(d, "MOD LONG previous");
    (void)dash_map(d, "SET SHORT select");      /* held, the dash opens its own menu */
    (void)dash_map(d, "OK SHORT select");
    (void)dash_map(d, "OK LONG back");
    (void)dash_map(d, "BACK SHORT back");
    (void)dash_map(d, "BACK LONG home");
    (void)dash_map(d, "SET DOUBLE back");
    d->spare = true;
}

/* The action pressed, or its place in the table. */
static enum c703_hid_action *find(struct dash *d, const char *key, const char *length) {
    const int n = !strcmp(length, "SHORT") ? 0 : !strcmp(length, "LONG") ? 1 : !strcmp(length, "DOUBLE") ? 2 : -1;
    for (int i = 0; n >= 0 && i < DASH_KEYS; ++i)
        if (!strcmp(key, key_names[i])) return &d->action[i][n];
    return NULL;
}

bool dash_map(struct dash *d, const char *text) {
    char key[8], length[8], action[12];
    if (sscanf(text, "%7s %7s %11s", key, length, action) != 3) return false;
    enum c703_hid_action *slot = find(d, key, length);
    for (int i = 0; slot && i < C703_HID_ACTION_COUNT; ++i)
        if (!strcmp(action, action_names[i])) {
            *slot = (enum c703_hid_action)i;
            if (slot == &d->action[SET][2]) d->spare = false;   /* the owner's own wish */
            return true;
        }
    return false;
}

static uint64_t now_ms(void) {
    struct timespec t;
    (void)clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000u + (uint64_t)t.tv_nsec / 1000000u;
}

static void show(struct dash *d, bool visible) {
    if (atomic_exchange(&d->visible, visible) == visible) return;
    d->waiting = -1;
    if (visible) atomic_fetch_add(&d->entered, 1);
    if (d->keys) (void)c703_hid_queue_control(d->keys, visible);
    if (d->changed) d->changed(d->context, visible);
}

static void act(struct dash *d, int key, int n) {
    if (d->action[key][n]) (void)c703_hid_queue_push(d->keys, d->action[key][n]);
}

int dash_wait(struct dash *d, int most) {
    if (d->waiting < 0) return most;
    const uint64_t now = now_ms();
    if (now < d->waits_until) return (int)(d->waits_until - now) < most ? (int)(d->waits_until - now) : most;
    act(d, d->waiting, 0);
    d->waiting = -1;
    return most;
}

static void press(struct dash *d, int key, int n) {
    (void)dash_wait(d, 0);
    if (!n && d->waiting == key) {
        d->waiting = -1;
        act(d, key, 2);
        return;
    }
    if (d->waiting >= 0) act(d, d->waiting, 0);     /* another key: the one before was a single press */
    d->waiting = -1;
    if (!n && d->action[key][2] && !(key == SET && d->spare && d->others)) {
        d->waiting = key;
        d->waits_until = now_ms() + TWICE_MS;
    } else act(d, key, n);
}

void dash_line(struct dash *d, const char *line) {
    int mode;
    char key[8], length[8];
    if (!d->others && (!strncmp(line, "KEY OK ", 7) || !strncmp(line, "KEY BACK ", 9))) {
        d->others = true;
        const int fd = d->others_file ? open(d->others_file, O_WRONLY | O_CREAT | O_CLOEXEC, 0600) : -1;
        if (fd >= 0) close(fd);
    }
    if (!strncmp(line, "JOY ", 4)) atomic_store(&d->joystick, true);
    else if (sscanf(line, "MODE %d", &mode) == 1) show(d, mode == d->page);
    else if (!strncmp(line, "STATUS ", 7) && strcmp(line, "STATUS ready")) show(d, false);
    else if (sscanf(line, "KEY %7s %7s", key, length) == 2 && atomic_load(&d->visible) && d->keys) {
        const enum c703_hid_action *action = find(d, key, length);
        if (action) press(d, (int)((action - d->action[0]) / 3), (int)((action - d->action[0]) % 3));
    }
}

static bool wait_for(int fd, int stop_fd, int ms, bool *stop) {
    struct pollfd fds[] = {{stop_fd, POLLIN, 0}, {fd, POLLIN, 0}};
    int n;
    do { n = poll(fds, 2, ms); } while (n < 0 && errno == EINTR);
    *stop = n < 0 || fds[0].revents;
    return n > 0 && !*stop && fds[1].revents;
}

void dash_run(struct dash *d, int stop_fd) {
    bool stop = false;
    while (!stop) {
        struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons((uint16_t)d->port),
                                .sin_addr = {htonl(INADDR_LOOPBACK)}};
        const int fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
        if (fd >= 0 && !connect(fd, (struct sockaddr *)&a, sizeof(a))) {
            atomic_store(&d->connected, true);
            char text[512];
            size_t used = 0;
            uint64_t heard = now_ms();
            while (!stop && now_ms() - heard < QUIET_MS) {
                if (d->changed) d->changed(d->context, atomic_load(&d->visible));
                const bool more = wait_for(fd, stop_fd, dash_wait(d, AGAIN_MS), &stop);
                (void)dash_wait(d, 0);
                if (!more) continue;
                const ssize_t n = recv(fd, text + used, sizeof(text) - 1 - used, 0);
                if (n <= 0) break;
                heard = now_ms();
                used += (size_t)n;
                text[used] = 0;
                char *line = text, *end;
                while ((end = strchr(line, '\n'))) {
                    *end = 0;
                    dash_line(d, line);
                    line = end + 1;
                }
                used = strlen(line);
                memmove(text, line, used);
                if (used == sizeof(text) - 1) used = 0; /* no line is this long */
            }
        }
        if (fd >= 0) close(fd);
        atomic_store(&d->connected, false);
        show(d, false);
        if (!stop) (void)wait_for(-1, stop_fd, RETRY_MS, &stop);
    }
}
