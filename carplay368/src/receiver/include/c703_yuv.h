/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_YUV_H
#define C703_YUV_H
#include <stdbool.h>
#include <stdint.h>

/* Cropped planar 8-bit 4:2:0. The caller owns the planes until the call returns. */
struct c703_yuv {
    int width, height;
    bool full_range;
    int coefficients[4];
    const uint8_t *planes[3];
    int strides[3];
    /* Producer's local monotonic publication time; zero when not supplied.
     * Local callback metadata only, not part of the shared mailbox layout. */
    uint64_t published_ms;
};
#endif
