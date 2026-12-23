/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* Puts a plain picture on a layer of /dev/disp, as other programs of the dash do, and leaves it there.
 *   paint368 <channel> <layer> <z> <x,y,w,h> <colour, AARRGGBB> [alpha mode] [alpha]
 *   paint368 off <channel> <layer>
 *   paint368 hold <file>              keeps a file open, until it is killed
 *   gcc -static -I../src/rx368 paint368.c ../src/rx368/disp368.c -o paint368 */
#include "disp368.h"
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc == 3 && !strcmp(argv[1], "hold")) return open(argv[2], O_RDWR | O_NOCTTY) < 0 || pause();
    const int fd = open("/dev/disp", O_RDWR);
    struct disp_layer l = {.metadata_fd = -1};
    unsigned long arg[4] = {0, (unsigned long)&l, 1, 0};
    if (fd < 0 || argc < 4) return 2;
    if (!strcmp(argv[1], "off")) {
        l.channel = (unsigned)atoi(argv[2]);
        l.layer = (unsigned)atoi(argv[3]);
        return ioctl(fd, DISP_SET_CONFIG2, arg) != 0;
    }
    struct disp_rect r;
    struct disp_memory m;
    if (argc < 6 || sscanf(argv[4], "%d,%d,%d,%d", &r.x, &r.y, &r.w, &r.h) != 4 || !disp_memory_new(&m, r.w, r.h)) return 2;
    const uint32_t colour = (uint32_t)strtoul(argv[5], NULL, 16);
    for (int i = 0; i < m.stride / 4 * m.height; ++i) ((uint32_t *)(void *)m.pixels)[i] = colour;
    l = disp_picture(&m, &(struct disp_place){(unsigned)atoi(argv[1]), (unsigned)atoi(argv[2]), (unsigned)atoi(argv[3]), 0x104}, &r);
    l.alpha_mode = (uint8_t)(argc > 6 ? atoi(argv[6]) : 0);
    l.alpha_value = (uint8_t)(argc > 7 ? atoi(argv[7]) : 0);
    return ioctl(fd, DISP_SET_CONFIG2, arg) != 0;
}
