/* SPDX-License-Identifier: GPL-3.0-only */
#define _POSIX_C_SOURCE 200809L
#include "c703_cedar.h"
#include "c703_cedar_protocol.h"
#include "c703_frame_bridge.h"
#include "c703_video_pacing.h"
#include "c703_ram_log.h"
#include "c703_perf.h"
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

struct c703_cedar {
    int fd, cancel_fd;
    pid_t pid;
    struct c703_frame_bridge *frames;
    void (*first_frame)(void *, int, int);
    void *context;
    bool seen, failed;
    struct c703_video_pacing pacing;
    uint32_t held;              /* pictures the decoder has not given out */
    bool moving;                /* the last picture was not a whole one */
    uint64_t input_ms;          /* when it came */
    uint64_t pictures, shown, black, late;
    struct c703_measure exchange, decode, colours, screen, back, all;
    uint64_t next_stats_ns;
    bool unsaid;                /* a picture has come since the stats were written */
};

enum { QUIET_MS = 100 };

static uint64_t milliseconds(void) {
    struct timespec t;
    (void)clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000u + (uint64_t)t.tv_nsec / 1000000u;
}

/* The session thread used to block inside recv/waitpid after leaving the
 * theme. Use that session's cancellation pipe and one deadline per exchange. */
static int transfer(struct c703_cedar *c, void *data, size_t size, bool sending,
                    uint64_t deadline, bool cancellable) {
    uint8_t *p = data;
    while (size) {
        const uint64_t now = milliseconds();
        if (now >= deadline) return -1;
        struct pollfd fds[] = {{c->fd, sending ? POLLOUT : POLLIN, 0},
                              {cancellable ? c->cancel_fd : -1, POLLIN, 0}};
        int ready = poll(fds, 2, (int)(deadline - now));
        if (ready < 0 && errno == EINTR) continue;
        if (ready <= 0 || fds[1].revents || !(fds[0].revents & (sending ? POLLOUT : POLLIN))) return -1;
#ifdef MSG_NOSIGNAL
        const int flags = MSG_NOSIGNAL;
#else
        const int flags = 0;
#endif
        ssize_t n = sending ? send(c->fd, p, size, flags) : recv(c->fd, p, size, 0);
        if (n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) continue;
        if (n <= 0) return -1;
        p += (size_t)n;
        size -= (size_t)n;
    }
    return 0;
}

static void add_us(struct c703_measure *m, uint32_t us) { if (us) c703_measure_add(m, (uint64_t)us * 1000u); }

static int reply(struct c703_cedar *c, uint64_t deadline, bool cancellable) {
    uint8_t message[C703_CEDAR_REPLY];
    uint32_t n[C703_CEDAR_NUMBERS];
    if (transfer(c, message, sizeof(message), false, deadline, cancellable)) return -1;
    for (unsigned i = 0; i < C703_CEDAR_NUMBERS; ++i) n[i] = c703_cedar_u32(message + 4 * i);
    if (n[C703_CEDAR_STATUS]) return -1;
    c->shown += n[C703_CEDAR_SHOWN];
    c->black += n[C703_CEDAR_BLACK];
    c->held = n[C703_CEDAR_HELD];
    add_us(&c->decode, n[C703_CEDAR_DECODE_US]);
    add_us(&c->colours, n[C703_CEDAR_COLOURS_US]);
    add_us(&c->screen, n[C703_CEDAR_SCREEN_US]);
    add_us(&c->back, n[C703_CEDAR_BACK_US]);
    add_us(&c->all, n[C703_CEDAR_ALL_US]);
    if (!c->seen && n[C703_CEDAR_SHOWN]) {
        c->seen = true;
        if (c->first_frame) c->first_frame(c->context, (int)n[C703_CEDAR_WIDTH], (int)n[C703_CEDAR_HEIGHT]);
    }
    return 0;
}

/* The times are "average/most", in microseconds. "exchange" is all of it, with the way to the worker;
 * "worker" is all of it in the worker. */
static void video_stats(const struct c703_cedar *c, const char *stage) {
    if (!c->pictures) return;
    char line[C703_RAM_LOG_FILE_BYTES];
#define N(value) (unsigned long long)(value)
#define TIME(m) N(c703_measure_mean(&c->m)), N(c->m.max_us)
    const int size = snprintf(line, sizeof(line),
        "{\"stage\":\"%s\",\"frames\":%llu,\"shown\":%llu,\"black\":%llu,\"late\":%llu,\"held\":%u,"
        "\"seen\":%s,\"lag_ms\":%llu,\"max_lag_ms\":%llu,\"exchange_us\":\"%llu/%llu\",\"decode_us\":\"%llu/%llu\","
        "\"colours_us\":\"%llu/%llu\",\"screen_us\":\"%llu/%llu\",\"back_us\":\"%llu/%llu\",\"worker_us\":\"%llu/%llu\"}\n",
        stage, N(c->pictures), N(c->shown), N(c->black), N(c->late), c->held, c->seen ? "true" : "false",
        N(c->pacing.lag), N(c->pacing.max_lag), TIME(exchange), TIME(decode), TIME(colours), TIME(screen), TIME(back), TIME(all));
#undef TIME
#undef N
    (void)c703_ram_log_write(C703_RAM_LOG_VIDEO, line, (size_t)size);
}

/* A request without data. */
static int order(struct c703_cedar *c, uint8_t kind, uint32_t wait_ms, bool cancellable) {
    uint8_t header[C703_CEDAR_HEADER] = {[4] = kind};
    const uint64_t deadline = milliseconds() + wait_ms;
    return transfer(c, header, sizeof(header), true, deadline, cancellable) || reply(c, deadline, cancellable) ? -1 : 0;
}

void c703_cedar_free(struct c703_cedar *c) {
    if (!c) return;
    c703_frame_bridge_hide(c->frames);
    if (c->fd >= 0) {
        if (!c->failed) (void)order(c, C703_CEDAR_STOP, 200, false);
        close(c->fd);
    }
    if (c->pid > 0) {
        const uint64_t deadline = milliseconds() + 100u;
        for (;;) {
            pid_t done = waitpid(c->pid, NULL, WNOHANG);
            if (done == c->pid || (done < 0 && errno != EINTR)) break;
            if (done < 0) continue;
            if (milliseconds() >= deadline) { (void)kill(c->pid, SIGKILL); break; }
            (void)poll(NULL, 0, 5);
        }
        while (waitpid(c->pid, NULL, 0) < 0 && errno == EINTR) {}
    }
    video_stats(c, c->failed ? "FAILED" : "CLOSED");
    c703_frame_bridge_close(c->frames);
    free(c);
}

struct c703_cedar *c703_cedar_new(const char *worker, int frame_fd, int cancel_fd,
                                  void (*first_frame)(void *, int, int), void *context) {
    if (!worker || frame_fd < 0) return NULL;
    struct c703_cedar *c = calloc(1, sizeof(*c));
    if (!c) return NULL;
    c->fd = -1;
    c->cancel_fd = cancel_fd;
    c->frames = c703_frame_bridge_open(frame_fd, true);
    c->first_frame = first_frame;
    c->context = context;
    int pair[2] = {-1, -1}, frame_copy = -1, socket_copy = -1;
    if (!c->frames || socketpair(AF_UNIX, SOCK_STREAM, 0, pair)) goto fail;
    c->fd = pair[0];
    if (fcntl(pair[0], F_SETFD, FD_CLOEXEC) || fcntl(pair[1], F_SETFD, FD_CLOEXEC) ||
        fcntl(pair[0], F_SETFL, O_NONBLOCK)) goto fail;
#ifdef SO_NOSIGPIPE
    const int enabled = 1;
    if (setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled))) goto fail;
#endif
    /* Source copies above 4 make dup2 safe even when frame_fd is 3 or 4. */
    frame_copy = fcntl(frame_fd, F_DUPFD_CLOEXEC, 5);
    socket_copy = fcntl(pair[1], F_DUPFD_CLOEXEC, 5);
    if (frame_copy < 0 || socket_copy < 0) goto fail;
    posix_spawn_file_actions_t actions;
    if (posix_spawn_file_actions_init(&actions)) goto fail;
    int rc = posix_spawn_file_actions_adddup2(&actions, socket_copy, C703_CEDAR_SOCKET_FD);
    if (!rc) rc = posix_spawn_file_actions_adddup2(&actions, frame_copy, C703_CEDAR_FRAME_FD);
    if (!rc) rc = posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    if (!rc) rc = posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    char *const argv[] = {(char *)worker, NULL};
    if (!rc) rc = posix_spawn(&c->pid, worker, &actions, NULL, argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    close(pair[1]); pair[1] = -1;
    close(frame_copy); frame_copy = -1;
    close(socket_copy); socket_copy = -1;
    if (rc || reply(c, milliseconds() + 2000u, true)) goto fail;
    return c;
fail:
    if (pair[1] >= 0) close(pair[1]);
    if (frame_copy >= 0) close(frame_copy);
    if (socket_copy >= 0) close(socket_copy);
    c->failed = true;
    c703_cedar_free(c);
    return NULL;
}

/* Once a second, and once more when the pictures stop. */
static void running_stats(struct c703_cedar *c, uint64_t now) {
    if (!c->unsaid || now < c->next_stats_ns) return;
    video_stats(c, "RUNNING");
    c->next_stats_ns = c703_perf_ns() + 1000000000u;
    c->unsaid = false;
}

static int item(struct c703_cedar *c, c703_screen_kind kind, bool idr, uint64_t sender_ns,
                const uint8_t *data, size_t size, bool late) {
    uint8_t header[C703_CEDAR_HEADER] = {0};
    c703_cedar_put32(header, (uint32_t)size);
    header[4] = (uint8_t)kind;
    header[5] = idr;
    header[6] = late ? C703_CEDAR_LATE : 0;
    c703_cedar_put64(header + 8, sender_ns);
    const uint64_t deadline = milliseconds() + 2000u;
    const uint64_t started=c703_perf_ns();
    const int result=transfer(c, header, sizeof(header), true, deadline, true) ||
        transfer(c, (void *)data, size, true, deadline, true) || reply(c, deadline, true) ? -1 : 0;
    if (kind==C703_SCREEN_FRAME) {
        const uint64_t ended=c703_perf_ns();
        c703_measure_add(&c->exchange,ended-started);
        c->unsaid = true;
        running_stats(c, ended);
    }
    return result;
}

bool c703_cedar_seen(void *context) { return ((const struct c703_cedar *)context)->seen; }

bool c703_cedar_keyframe_requested(void *context) {
    struct c703_cedar *c = context;
    if (milliseconds() - c->input_ms < QUIET_MS) return false;
    running_stats(c, UINT64_MAX);
    if (!c->held || !c->moving) return false;
    c->moving = false;
    return true;
}

static int failure(struct c703_cedar *c) {
    c->failed = true;
    video_stats(c, "FAILED");
    c703_frame_bridge_hide(c->frames);
    (void)shutdown(c->fd, SHUT_RDWR);
    return -1;
}

void c703_cedar_forget(struct c703_cedar *c) {
    if (!c || c->failed) return;
    video_stats(c, "ENDED");
    c->seen = c->moving = false;
    c->pacing = (struct c703_video_pacing){.max_lag = c->pacing.max_lag};
    if (order(c, C703_CEDAR_FORGET, 2000, false)) (void)failure(c);
}

int c703_cedar_input(void *context, c703_screen_kind kind, bool idr, uint64_t sender_ns,
                      const uint8_t *data, size_t size) {
    struct c703_cedar *c = context;
    if (!c || c->failed) return -1;
    if (!data || !size || size > C703_SCREEN_MAX_BODY ||
        (kind != C703_SCREEN_CONFIG && kind != C703_SCREEN_FRAME)) return failure(c);
    bool late = false;
    if (kind == C703_SCREEN_FRAME) {
        ++c->pictures;
        c->input_ms = milliseconds();
        c->moving = !idr;
        late = c703_video_late(&c->pacing, sender_ns, c->input_ms) && c->seen;
        c->late += late;
    }
    return item(c, kind, idr, sender_ns, data, size, late) ? failure(c) : 0;
}
