/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_h4.h"
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <unistd.h>

void c703_h4_close(c703_h4 *h) {
    if (!h) return;
    volatile uint8_t *p = (void *)h;
    for (size_t i = 0; i < sizeof(*h); ++i) p[i] = 0;
    h->fd = -1;
}

int c703_h4_init(c703_h4 *h, int fd) {
    if (!h || fd < 0 || !isatty(fd)) return C703_INVALID;
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || !(flags & O_NONBLOCK) || (flags & O_ACCMODE) != O_RDWR) return C703_INVALID;
    c703_h4_close(h);
    h->fd = fd;
    return 0;
}

struct pollfd c703_h4_poll(const c703_h4 *h) {
    short events = h->written < h->queued ? POLLIN | POLLOUT : POLLIN;
    return (struct pollfd){h->fd, events, 0};
}

static size_t acl_length(const uint8_t *data) {
    return (size_t)data[2] | (size_t)data[3] << 8;
}

int c703_h4_write(void *context, uint8_t kind, const uint8_t *data, size_t size) {
    c703_h4 *h = context;
    if (!h || h->fd < 0 || !data) return C703_INVALID;
    if (kind == C703_HCI_COMMAND) {
        if (size < 3 || size != 3u + data[2]) return C703_INVALID;
    } else if (kind == C703_HCI_ACL) {
        if (size < 4 || size > sizeof(h->input) || size != 4u + acl_length(data)) return C703_INVALID;
    } else return C703_INVALID;
    if (size + 1 > sizeof(h->output) - (h->queued - h->written)) return C703_NO_SPACE;
    if (size + 1 > sizeof(h->output) - h->queued) {
        h->queued -= h->written;
        memmove(h->output, h->output + h->written, h->queued);
        h->written = 0;
    }
    h->output[h->queued++] = kind;
    memcpy(h->output + h->queued, data, size);
    h->queued += size;
    return 0;
}

static int feed(c703_h4 *h, const uint8_t *data, size_t size,
                c703_hci_write_fn receive, void *context) {
    while (size) {
        if (!h->kind) {
            h->kind = *data++;
            --size;
            if (h->kind != C703_HCI_ACL && h->kind != C703_HCI_EVENT) return C703_H4_IO;
        }
        size_t header = h->kind == C703_HCI_EVENT ? 2u : 4u;
        size_t count = (h->total ? h->total : header) - h->used;
        if (count > size) count = size;
        memcpy(h->input + h->used, data, count);
        h->used += count;
        data += count;
        size -= count;
        if (!h->total && h->used == header) {
            size_t body = h->kind == C703_HCI_EVENT ? h->input[1] : acl_length(h->input);
            if (body > sizeof(h->input) - header) return C703_H4_IO;
            h->total = header + body;
        }
        if (h->total && h->used == h->total) {
            int rc = receive(context, h->kind, h->input, h->total);
            h->kind = 0;
            h->used = h->total = 0;
            if (rc) return rc;
        }
    }
    return 0;
}

static bool retryable(void) {
    return errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK;
}

int c703_h4_dispatch(c703_h4 *h, short events, c703_hci_write_fn receive, void *context) {
    if (!h || h->fd < 0 || !receive) return C703_INVALID;
    if (events & (POLLHUP | POLLERR | POLLNVAL)) return C703_H4_IO;
    if (events & POLLIN) {
        uint8_t data[1024];
        ssize_t n = read(h->fd, data, sizeof(data));
        if (!n || (n < 0 && !retryable())) return C703_H4_IO;
        if (n > 0) {
            int rc = feed(h, data, (size_t)n, receive, context);
            if (rc) return rc;
        }
    }
    if ((events & POLLOUT) && h->written < h->queued) {
        ssize_t n = write(h->fd, h->output + h->written, h->queued - h->written);
        if (!n || (n < 0 && !retryable())) return C703_H4_IO;
        if (n > 0) {
            h->written += (size_t)n;
            if (h->written == h->queued) h->written = h->queued = 0;
        }
    }
    return 0;
}
