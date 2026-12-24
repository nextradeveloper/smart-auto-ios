/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* A decoded picture as the B, G, R, A rows a UI channel of the display takes.
 *
 * On the processor, like the way that upstream's receiver ran on a 703T; the graphics unit
 * would need the Launcher's libraries. See docs/ABI_368G.md for what it costs. */
#ifndef PIXELS368_H
#define PIXELS368_H

#include <stdbool.h>
#include <stdint.h>

struct yuv_picture {
    const uint8_t *y, *u, *v;  /* the first sample of each that is shown */
    int y_stride, c_stride;
    int c_step;                /* 1: u and v apart, 2: next to each other */
    int width, height;         /* half as many u and v each way, rounded up */
    bool bt709, full_range;
};

void pixels_bgra(uint8_t *out, int out_stride, const struct yuv_picture *);

#endif
