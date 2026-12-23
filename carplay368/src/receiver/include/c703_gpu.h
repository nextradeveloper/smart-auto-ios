/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_GPU_H
#define C703_GPU_H
#include <stdbool.h>
#include <stdint.h>
struct c703_gpu;
struct c703_gpu *c703_gpu_new(void);
void c703_gpu_free(struct c703_gpu *);
const char *c703_gpu_renderer(struct c703_gpu *);
/* Planar 8-bit 4:2:0, already cropped source pointers, byte strides.
 * Coefficients use sws_getCoefficients' documented fixed-point table. */
int c703_gpu_convert(struct c703_gpu *, const uint8_t *const source[3], const int strides[3],
                     int width, int height, bool full_range, const int coefficients[4],
                     uint8_t *bgra, int target_stride);
#endif
