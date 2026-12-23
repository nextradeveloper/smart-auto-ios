/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* One hardware video layer of the 368G's display engine, through /dev/disp.
 *
 * The layout of struct layer and the ioctl numbers were read from the dash's own
 * /usr/lib/libsdk_disp.so (HwDisplay::aut_hwd_layer_set_src, the path that is
 * given a dma-buf); see docs/ABI_368G.md. Nothing here has run on a dash yet. */
#ifndef DISP368_H
#define DISP368_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { DISP_SET_CONFIG2 = 0x49, DISP_GET_CONFIG2 = 0x4a };
enum { DISP_CHANNELS = 4, DISP_LAYERS = 4, DISP_VIDEO_CHANNELS = 2, DISP_ZORDER_MAX = 15 };
enum { DISP_YUV420P = 0x46, DISP_NV12 = 0x4c, DISP_NV21 = 0x4d };
enum { DISP_BT709 = 0x101, DISP_BT601 = 0x104, DISP_FULL_RANGE = 0x100 };

struct disp_layer {
    uint32_t mode;             /* 0x00  0: a buffer, 1: one colour */
    uint8_t zorder;            /* 0x04 */
    uint8_t alpha_mode;        /* 0x05  1: the whole layer has alpha_value */
    uint8_t alpha_value;       /* 0x06 */
    uint8_t pad0;
    int32_t win[4];            /* 0x08  x, y, w, h on the screen */
    uint32_t b_trd, trd_mode;  /* 0x18 */
    int32_t fd;                /* 0x20  dma-buf */
    uint32_t size[3][2];       /* 0x24  w, h of each plane, in samples */
    uint32_t align[3];         /* 0x3c */
    uint32_t format;           /* 0x48 */
    uint32_t color_space;      /* 0x4c */
    uint32_t right_fd;         /* 0x50 */
    uint32_t pre_multiply;     /* 0x54 */
    int64_t crop[4];           /* 0x58  x, y, w, h, 32.32 fixed point */
    uint32_t flags;            /* 0x78 */
    uint32_t scan;             /* 0x7c */
    uint8_t other[0x2c];       /* 0x80 */
    int32_t metadata_fd;       /* 0xac  -1: none */
    uint8_t other2[0x20];      /* 0xb0 */
    uint8_t enable;            /* 0xd0 */
    uint8_t pad1[3];
    uint32_t channel;          /* 0xd4 */
    uint32_t layer;            /* 0xd8 */
    uint32_t pad2;
};
#define AT(field, where) _Static_assert(offsetof(struct disp_layer, field) == (where), #field)
AT(win, 0x08); AT(fd, 0x20); AT(size, 0x24); AT(align, 0x3c); AT(format, 0x48); AT(color_space, 0x4c);
AT(crop, 0x58); AT(flags, 0x78); AT(metadata_fd, 0xac); AT(enable, 0xd0); AT(channel, 0xd4); AT(layer, 0xd8);
#undef AT
_Static_assert(sizeof(struct disp_layer) == 0xe0, "layer config");

struct disp_rect { int x, y, w, h; };

/* A free video layer and the zorder that puts it over everything shown now.
 * False: the display did not answer, or every video channel is in use. */
struct disp_place { unsigned channel, layer, zorder; };
bool disp_find_place(int fd, struct disp_place *);
int disp_get(int fd, unsigned channel, unsigned layer, struct disp_layer *);
int disp_set(int fd, struct disp_layer *);
int disp_off(int fd, unsigned channel, unsigned layer);

#endif
