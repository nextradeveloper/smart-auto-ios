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
    bool notified, failed;
    struct c703_video_pacing pacing;
    uint8_t config[1024];
    size_t config_size;
    uint64_t frames_seen, decode_only, dropped, resyncs;
    struct c703_measure exchange;
    uint64_t next_stats_ns;
};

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

static int reply(struct c703_cedar *c, uint64_t deadline, bool cancellable) {
    uint8_t message[C703_CEDAR_REPLY];
    if (transfer(c, message, sizeof(message), false, deadline, cancellable) || c703_cedar_u32(message)) return -1;
    if (!c->notified && c703_cedar_u32(message + 12)) {
        c->notified = true;
        if (c->first_frame) c->first_frame(c->context,
            (int)c703_cedar_u32(message + 4), (int)c703_cedar_u32(message + 8));
    }
    return 0;
}

static void video_stats(const struct c703_cedar *c, const char *stage) {
    if (!c->frames_seen) return;
    char line[C703_RAM_LOG_FILE_BYTES];
    const int size = snprintf(line, sizeof(line),
        "{\"stage\":\"%s\",\"frames\":%llu,\"decode_only\":%llu,\"dropped\":%llu,"
        "\"resyncs\":%llu,\"lag_ms\":%llu,\"max_lag_ms\":%llu,"
        "\"baseline_rebases\":%llu,\"await_idr\":%s,"
        "\"decode_exchange_scope\":\"ipc+decode+publish\",\"decode_exchange_us\":%llu,"
        "\"decode_exchange_avg_us\":%llu,\"decode_exchange_max_us\":%llu,\"decode_exchange_samples\":%llu}\n",
        stage, (unsigned long long)c->frames_seen, (unsigned long long)c->decode_only,
        (unsigned long long)c->dropped, (unsigned long long)c->resyncs,
        (unsigned long long)c->pacing.lag, (unsigned long long)c->pacing.max_lag,
        (unsigned long long)c->pacing.baseline_rebases, c->pacing.await_idr ? "true" : "false",
        (unsigned long long)c->exchange.last_us,(unsigned long long)c703_measure_mean(&c->exchange),
        (unsigned long long)c->exchange.max_us,(unsigned long long)c->exchange.samples);
    (void)c703_ram_log_write(C703_RAM_LOG_VIDEO, line, (size_t)size);
}

void c703_cedar_free(struct c703_cedar *c) {
    if (!c) return;
    c703_frame_bridge_hide(c->frames);
    if (c->fd >= 0) {
        uint8_t stop[C703_CEDAR_HEADER] = {[4] = C703_CEDAR_STOP};
        const uint64_t deadline = milliseconds() + 200u;
        if (!c->failed && !transfer(c, stop, sizeof(stop), true, deadline, false)) (void)reply(c, deadline, false);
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

static int item(struct c703_cedar *c, c703_screen_kind kind, bool idr, uint64_t sender_ns,
                const uint8_t *data, size_t size, bool display) {
    uint8_t header[C703_CEDAR_HEADER] = {0};
    c703_cedar_put32(header, (uint32_t)size);
    header[4] = (uint8_t)kind;
    header[5] = idr;
    /* A codec update within this live session must not expose the OEM QR
     * while Cedar waits for the replacement IDR. Close/failure still hides. */
    header[6] = kind == C703_SCREEN_CONFIG ? C703_CEDAR_PRESERVE_FRAME :
        display ? 0 : C703_CEDAR_DECODE_ONLY;
    c703_cedar_put64(header + 8, sender_ns);
    if (kind == C703_SCREEN_CONFIG) c->notified = false;
    const uint64_t deadline = milliseconds() + 2000u;
    const uint64_t started=c703_perf_ns();
    const int result=transfer(c, header, sizeof(header), true, deadline, true) ||
        transfer(c, (void *)data, size, true, deadline, true) || reply(c, deadline, true) ? -1 : 0;
    if (kind==C703_SCREEN_FRAME) {
        const uint64_t ended=c703_perf_ns();
        c703_measure_add(&c->exchange,ended-started);
        if (ended>=c->next_stats_ns) {video_stats(c,"RUNNING");c->next_stats_ns=ended+1000000000u;}
    }
    return result;
}

bool c703_cedar_keyframe_requested(void *context) {
    struct c703_cedar *c = context;
    bool requested = c->pacing.request;
    c->pacing.request = false;
    return requested;
}

void c703_cedar_caught_up(void *context) {
    struct c703_cedar *c = context;
    c703_video_drained(&c->pacing);
    video_stats(c, "KEYFRAME_REQUESTED");
}

int c703_cedar_input(void *context, c703_screen_kind kind, bool idr, uint64_t sender_ns,
                      const uint8_t *data, size_t size) {
    struct c703_cedar *c = context;
    if (!c || c->failed) return -1;
    if (!data || !size || size > C703_SCREEN_MAX_BODY ||
        (kind != C703_SCREEN_CONFIG && kind != C703_SCREEN_FRAME)) goto fail;
    enum c703_video_action action = C703_VIDEO_DRAW;
    const bool was_waiting = c->pacing.await_idr, was_drained = c->pacing.drained;
    if (kind == C703_SCREEN_CONFIG) {
        if (size > sizeof(c->config)) goto fail;
        memcpy(c->config, data, size);
        c->config_size = size;
        c->pacing = (struct c703_video_pacing){.max_lag = c->pacing.max_lag,
            .baseline_rebases = c->pacing.baseline_rebases};
    } else {
        ++c->frames_seen;
        action = c703_video_pace(&c->pacing, idr, sender_ns, milliseconds());
        if (action == C703_VIDEO_DROP) {
            ++c->dropped;
            if (!was_waiting || was_drained) video_stats(c, "WAIT_IDR");
            return 0;
        }
        if (action == C703_VIDEO_RESTART) {
            if (!c->config_size || item(c, C703_SCREEN_CONFIG, false, 0, c->config, c->config_size, false)) goto fail;
            ++c->resyncs;
        }
        if (action == C703_VIDEO_DECODE_ONLY) ++c->decode_only;
    }
    if (item(c, kind, idr, sender_ns, data, size, action != C703_VIDEO_DECODE_ONLY)) goto fail;
    if (action == C703_VIDEO_RESTART) video_stats(c, "RECOVERED");
    else if (kind == C703_SCREEN_CONFIG) video_stats(c, "CONFIGURED");
    return 0;
fail:
    c->failed = true;
    video_stats(c, "FAILED");
    c703_frame_bridge_hide(c->frames);
    (void)shutdown(c->fd, SHUT_RDWR);
    return -1;
}
