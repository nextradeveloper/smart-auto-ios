/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_RAM_LOG_H
#define C703_RAM_LOG_H

#include <fcntl.h>
#include <stddef.h>
#include <unistd.h>

/* Five overwrite-only summaries plus status.new during atomic replacement.
 * The requested 10 MiB budget applies to logs, not video or the RAM payload.
 * No append files, history copies, periodic sweeper or logging thread. */
enum {
    C703_RAM_LOG_BUDGET_BYTES = 10 * 1024 * 1024,
    C703_RAM_LOG_FILE_BYTES = 4096,
    C703_RAM_LOG_FILE_COUNT = 6,
    C703_RAM_LOG_MAX_BYTES = C703_RAM_LOG_FILE_COUNT * C703_RAM_LOG_FILE_BYTES
};

#define C703_RAM_LOG_STATUS "/tmp/carplay368-run/status"
#define C703_RAM_LOG_KEYS "/tmp/carplay368-run/keys-state"
#define C703_RAM_LOG_CEDAR "/tmp/carplay368-run/cedar-error"
#define C703_RAM_LOG_VIDEO "/tmp/carplay368-run/video-stats"
#define C703_RAM_LOG_RENDER "/tmp/carplay368-run/render-stats"

_Static_assert(C703_RAM_LOG_MAX_BYTES <= C703_RAM_LOG_BUDGET_BYTES, "RAM log budget exceeded");

/* A complete bounded snapshot replaces the previous one. Refuse oversized
 * formatting results before opening the file; logging never grows a queue. */
static inline int c703_ram_log_write(const char *path, const void *data, size_t size) {
    if (size >= C703_RAM_LOG_FILE_BYTES) return -1;
    const int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    if (fd < 0) return -1;
    const ssize_t written = write(fd, data, size);
    const int closed = close(fd);
    return written == (ssize_t)size && !closed ? 0 : -1;
}

#endif
