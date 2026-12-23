/* SPDX-License-Identifier: AGPL-3.0-or-later */
#include "disp368.h"
#include <string.h>
#include <sys/ioctl.h>

#ifdef RX368_TEST
int test_disp_ioctl(int fd, unsigned long request, unsigned long *arg);
#define disp_ioctl test_disp_ioctl
#else
static int disp_ioctl(int fd, unsigned long request, unsigned long *arg) { return ioctl(fd, request, arg); }
#endif

static int one(int fd, unsigned long request, struct disp_layer *l) {
    unsigned long arg[4] = {0, (unsigned long)l, 1, 0};
    return disp_ioctl(fd, request, arg) < 0 ? -1 : 0;
}

int disp_get(int fd, unsigned channel, unsigned layer, struct disp_layer *l) {
    memset(l, 0, sizeof(*l));
    l->channel = channel;
    l->layer = layer;
    return one(fd, DISP_GET_CONFIG2, l);
}

int disp_set(int fd, struct disp_layer *l) { return one(fd, DISP_SET_CONFIG2, l); }

int disp_off(int fd, unsigned channel, unsigned layer) {
    struct disp_layer l = {.metadata_fd = -1, .channel = channel, .layer = layer};
    return one(fd, DISP_SET_CONFIG2, &l);
}

bool disp_find_place(int fd, struct disp_place *place) {
    unsigned top = 0, answers = 0;
    int free_channel = -1;
    for (unsigned c = 0; c < DISP_CHANNELS; ++c) {
        bool used = false, known = true;
        for (unsigned n = 0; n < DISP_LAYERS; ++n) {
            struct disp_layer l;
            if (disp_get(fd, c, n, &l)) { known = false; break; }
            ++answers;
            if (!l.enable) continue;
            used = true;
            if (l.zorder > top) top = l.zorder;
        }
        if (known && !used && free_channel < 0 && c < DISP_VIDEO_CHANNELS) free_channel = (int)c;
    }
    if (!answers || free_channel < 0) return false;
    *place = (struct disp_place){(unsigned)free_channel, 0, top < DISP_ZORDER_MAX ? top + 1 : DISP_ZORDER_MAX};
    return true;
}
