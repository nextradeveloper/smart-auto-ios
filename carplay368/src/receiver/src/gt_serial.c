/* SPDX-License-Identifier: GPL-3.0-only */
#define _GNU_SOURCE
#include "c703_gt_serial.h"
#include <fcntl.h>
#include <sys/ioctl.h>
#include <unistd.h>

int c703_gt_serial_open(const char *device, struct termios *saved) {
    int fd = open(device, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return -1;
    if (ioctl(fd, TIOCEXCL) || tcgetattr(fd, saved)) goto fail;
    struct termios raw = *saved;
    cfmakeraw(&raw);
    raw.c_cflag |= CREAD | CLOCAL | CRTSCTS;
    /* The preceding HCI reset can leave events after its command-complete
     * reply. They belong to the old entry, not an unavailable new UART. */
    if (cfsetispeed(&raw, B1500000) || cfsetospeed(&raw, B1500000) ||
        tcsetattr(fd, TCSANOW, &raw) || tcflush(fd, TCIOFLUSH)) goto fail;
    return fd;
fail:
    close(fd);
    return -1;
}
