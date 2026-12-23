/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_hid_queue.h"

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdlib.h>
#include <unistd.h>

struct c703_hid_queue {
    int pipe[2];
    pthread_mutex_t mutex;
    bool owned;
};

struct c703_hid_queue *c703_hid_queue_new(void) {
    struct c703_hid_queue *queue = calloc(1, sizeof(*queue));
    if (!queue) return NULL;
    if (pipe(queue->pipe)) {
        free(queue);
        return NULL;
    }
    for (unsigned i = 0; i < 2; ++i) {
        int flags = fcntl(queue->pipe[i], F_GETFL);
        if (flags < 0 || fcntl(queue->pipe[i], F_SETFL, flags | O_NONBLOCK) ||
            fcntl(queue->pipe[i], F_SETFD, FD_CLOEXEC)) {
            close(queue->pipe[0]);
            close(queue->pipe[1]);
            free(queue);
            return NULL;
        }
    }
    int result = pthread_mutex_init(&queue->mutex, NULL);
    if (result) {
        close(queue->pipe[0]);
        close(queue->pipe[1]);
        free(queue);
        errno = result;
        return NULL;
    }
    return queue;
}

void c703_hid_queue_free(struct c703_hid_queue *queue) {
    close(queue->pipe[0]);
    close(queue->pipe[1]);
    pthread_mutex_destroy(&queue->mutex);
    free(queue);
}

int c703_hid_queue_fd(const struct c703_hid_queue *queue) {
    return queue->pipe[0];
}

int c703_hid_queue_control(struct c703_hid_queue *queue, bool owned) {
    pthread_mutex_lock(&queue->mutex);
    queue->owned = owned;
    int result = 0;
    if (!owned) {
        uint8_t discard[128];
        for (;;) {
            ssize_t size = read(queue->pipe[0], discard, sizeof(discard));
            if (size > 0 || (size < 0 && errno == EINTR)) continue;
            if (size < 0 && errno == EAGAIN) break;
            result = -1;
            break;
        }
    }
    pthread_mutex_unlock(&queue->mutex);
    return result;
}

int c703_hid_queue_push(struct c703_hid_queue *queue, enum c703_hid_action action) {
    if (action <= C703_HID_NONE || action >= C703_HID_ACTION_COUNT) {
        errno = EINVAL;
        return -1;
    }
    pthread_mutex_lock(&queue->mutex);
    int result = 0;
    if (queue->owned) {
        const uint8_t code = (uint8_t)action;
        ssize_t size;
        do { size = write(queue->pipe[1], &code, sizeof(code)); } while (size < 0 && errno == EINTR);
        result = size == 1 ? 1 : -1;
    }
    pthread_mutex_unlock(&queue->mutex);
    return result;
}

int c703_hid_queue_next(void *context, enum c703_hid_action *action) {
    struct c703_hid_queue *queue = context;
    *action = C703_HID_NONE;
    pthread_mutex_lock(&queue->mutex);
    int result = 0;
    if (queue->owned) {
        uint8_t code;
        ssize_t size;
        do { size = read(queue->pipe[0], &code, sizeof(code)); } while (size < 0 && errno == EINTR);
        if (size == 1) {
            *action = (enum c703_hid_action)code;
            result = 1;
        } else if (!(size < 0 && errno == EAGAIN)) {
            result = -1;
        }
    }
    pthread_mutex_unlock(&queue->mutex);
    return result;
}
