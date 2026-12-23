/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* Stand-in for /dev/disp in test builds (-DRX368_TEST): the layers live in a file that
 * the test reads and writes, FAKE_DISP; every SET is appended to FAKE_DISP.log. */
#include "../src/rx368/disp368.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int test_disp_ioctl(int fd, unsigned long request, unsigned long *arg);
int test_disp_ioctl(int fd, unsigned long request, unsigned long *arg) {
    (void)fd;
    struct disp_layer *l = (struct disp_layer *)arg[1];
    const char *path = getenv("FAKE_DISP");
    if (!path || arg[0] || arg[2] != 1 || arg[3] || l->channel >= DISP_CHANNELS || l->layer >= DISP_LAYERS) {
        errno = EINVAL;
        return -1;
    }
    const off_t at = (off_t)((l->channel * DISP_LAYERS + l->layer) * sizeof(*l));
    const int f = open(path, O_RDWR);
    ssize_t n = -1;
    if (request == DISP_GET_CONFIG2) {
        const unsigned channel = l->channel, layer = l->layer;
        n = pread(f, l, sizeof(*l), at);
        l->channel = channel;
        l->layer = layer;
    } else if (request == DISP_SET_CONFIG2) {
        n = pwrite(f, l, sizeof(*l), at);
        char log[256];
        (void)snprintf(log, sizeof(log), "%s.log", path);
        FILE *o = fopen(log, "a");
        if (o) {
            (void)fprintf(o, "set %u.%u enable %u z %u fd %d\n", l->channel, l->layer, l->enable, l->zorder, l->fd);
            (void)fclose(o);
        }
    }
    close(f);
    return n == (ssize_t)sizeof(*l) ? 0 : -1;
}
