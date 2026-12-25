/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* One picture on the 368G's display engine, through /dev/disp, and the memory for it.
 *
 * Read from the dash's kernel image and /usr/lib/libsdk_disp.so; see docs/ABI_368G.md.
 * Screen 0 has one video channel, 0, and three UI channels, 1 to 3. The Launcher draws on
 * 1.0 and puts a mirrored phone on 0.0. A UI channel takes 32-bit RGB only, and that is where
 * this picture goes: the video channel belongs to the Launcher. */
#ifndef DISP368_H
#define DISP368_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { DISP_GET_CONFIG = 0x48 };
enum { DISP_SET_CONFIG2 = 0x49, DISP_GET_CONFIG2 = 0x4a };
enum { DISP_FIRST_UI = 1, DISP_CHANNELS = 4, DISP_LAYERS = 4 };
enum { DISP_ARGB8888 = 0, DISP_LAST_RGB = 0x17 }; /* 0: B, G, R, A in memory */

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

/* 1: *l is the layer as it is now. 0: this screen has no such layer. -1: no answer. */
int disp_get(int fd, unsigned channel, unsigned layer, struct disp_layer *l);
/* Only for a layer that disp_get found: the kernel does not check that it exists.
 * True when the layer is on as asked: a buffer the display cannot use only switches it off. */
bool disp_put(int fd, struct disp_layer *l);
/* The same place, size and kind of picture; whose buffer it is cannot be told. */
bool disp_same(const struct disp_layer *a, const struct disp_layer *b);
/* Take *l off, unless something else is in its place by now. */
void disp_off(int fd, const struct disp_layer *l);
/* The next picture for a layer that disp_put has put on: one request, and nothing read back. */
bool disp_next(int fd, struct disp_layer *l);

/* The layers that are on, from the kernel's own list: nothing is asked of /dev/disp. Only what the list
 * says is filled in, and layers without a size are left out. How many, or -1: there is no such list. */
int disp_list(struct disp_layer *l, int most);
/* The same, room for DISP_CHANNELS * DISP_LAYERS, also from a kernel without the list. -1: no answer. */
int disp_all(int fd, struct disp_layer *l);

/* A layer stays on when its program is killed. So what is on is written down first, and
 * another program can take it off by that. */
bool disp_note(const struct disp_layer *l);
void disp_off_noted(void);

enum disp_answer { DISP_OK, DISP_SILENT, DISP_NO_DASHBOARD, DISP_NONE_FREE };
const char *disp_answer_name(enum disp_answer);

struct disp_place { unsigned channel, layer, zorder, color_space; bool mine_on; };
/* Where a picture that covers `area` goes: a UI channel with no other layer on, right over the
 * dashboard and under everything else. `mine` is the layer it has now, or NULL. Asked again
 * while the picture shows, because the Launcher and the camera box take channels too. */
enum disp_answer disp_find_place(int fd, const struct disp_rect *area, const struct disp_layer *mine,
                                 struct disp_place *place);

/* A picture in memory that this process writes and the display reads. */
struct disp_memory { int fd; uint8_t *pixels; int width, height, stride; };
bool disp_memory_new(struct disp_memory *, int width, int height);
void disp_memory_free(struct disp_memory *);
/* It as a layer, filling `window`. */
struct disp_layer disp_picture(const struct disp_memory *, const struct disp_place *, const struct disp_rect *window);

#endif
