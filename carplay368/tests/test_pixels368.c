/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* The conversion against the equations of the standards, computed the slow way.
 *   gcc -O2 -I../src/rx368 test_pixels368.c ../src/rx368/pixels368.c -lm -o t && ./t */
#include "pixels368.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint8_t to_byte(double v) { return v < 0 ? 0 : v > 255 ? 255 : (uint8_t)lround(v); }

static int check(int width, int height, int step, bool u_first, bool bt709, bool full, unsigned seed) {
    enum { PAD = 48 };
    const int y_stride = ((width + 31) & ~31) + 32, c_stride = step == 2 ? y_stride : y_stride / 2;
    const int rows = (height + 1) / 2, samples = (width + 1) / 2, out_stride = width * 4 + 20;
    /* Exactly as many bytes as the picture has: reading past them is an error (-fsanitize=address). */
    uint8_t *y = malloc((size_t)(y_stride * (height - 1) + width));
    uint8_t *c = malloc((size_t)(c_stride * (rows - 1) + samples * step));
    uint8_t *c2 = malloc((size_t)(c_stride * (rows - 1) + samples * step));
    uint8_t *out = malloc((size_t)(out_stride * height + PAD));
    srand(seed);
    for (int i = 0; i < y_stride * (height - 1) + width; ++i) y[i] = (uint8_t)rand();
    for (int i = 0; i < c_stride * (rows - 1) + samples * step; ++i) { c[i] = (uint8_t)rand(); c2[i] = (uint8_t)rand(); }
    memset(out, 0x5a, (size_t)(out_stride * height + PAD));
    const uint8_t *first = c, *second = step == 2 ? c + 1 : c2;
    const struct yuv_picture p = {.y = y, .u = u_first ? first : second, .v = u_first ? second : first, .y_stride = y_stride,
        .c_stride = c_stride, .c_step = step, .width = width, .height = height, .bt709 = bt709, .full_range = full};
    pixels_bgra(out, out_stride, &p);
    const double kr = bt709 ? 0.2126 : 0.299, kb = bt709 ? 0.0722 : 0.114, kg = 1 - kr - kb;
    const double ys = full ? 1 : 255.0 / 219, cs = full ? 1 : 255.0 / 224, black = full ? 0 : 16;
    int worst = 0, bad = 0;
    for (int r = 0; r < height; ++r)
        for (int x = 0; x < width; ++x) {
            const int i = x / 2, j = x % 2 && i + 1 < samples ? i + 1 : i;
            const uint8_t *ur = p.u + r / 2 * c_stride, *vr = p.v + r / 2 * c_stride;
            /* between two samples the program rounds their mean to a whole number */
            const double u = (ur[i * step] + ur[j * step] + 1) / 2 - 128, v = (vr[i * step] + vr[j * step] + 1) / 2 - 128;
            const double l = (y[r * y_stride + x] - black) * ys;
            const uint8_t want[4] = {to_byte(l + 2 * (1 - kb) * cs * u),
                                     to_byte(l - 2 * (1 - kb) * kb / kg * cs * u - 2 * (1 - kr) * kr / kg * cs * v),
                                     to_byte(l + 2 * (1 - kr) * cs * v), 255};
            for (int k = 0; k < 4; ++k) {
                const int e = abs(out[r * out_stride + x * 4 + k] - want[k]);
                if (e > worst) worst = e;
                bad += e > 1;
            }
        }
    /* nothing outside the picture is written */
    for (int r = 0; r < height; ++r)
        for (int i = width * 4; i < out_stride; ++i) bad += out[r * out_stride + i] != 0x5a;
    for (int i = 0; i < PAD; ++i) bad += out[out_stride * height + i] != 0x5a;
    if (bad) printf("BAD %dx%d step %d u first %d bt709 %d full %d: worst %d, %d wrong\n", width, height, step, u_first, bt709, full, worst, bad);
    free(y); free(c); free(c2); free(out);
    return bad ? 1 : 0;
}

int main(void) {
    static const int sizes[][2] = {{1280, 524}, {1280, 1}, {16, 16}, {2, 2}, {1, 1}, {17, 3}, {30, 6}, {32, 5}, {33, 7},
                                   {34, 2}, {47, 9}, {48, 4}, {62, 11}, {1278, 13}, {800, 480}};
    int bad = 0, runs = 0;
    for (unsigned i = 0; i < sizeof(sizes) / sizeof(*sizes); ++i)
        for (int k = 0; k < 16; ++k, ++runs)
            bad += check(sizes[i][0], sizes[i][1], k & 1 ? 2 : 1, k & 2, k & 4, k & 8, i * 16u + (unsigned)k);
    printf("%d of %d right\n%s\n", runs - bad, runs, bad ? "FAIL" : "OK");
    return bad != 0;
}
