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
    /* in two pieces, as the threads of worker368 share it */
    const int middle = height / 3 & ~1;
    pixels_bgra(out, out_stride, &p, middle, height);
    pixels_bgra(out, out_stride, &p, 0, middle);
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

/* Another size: against floating point, with exactly as many bytes as the picture has. */
static double sample(const uint8_t *s, int stride, int step, int w, int h, int x, int y, int tw, int th) {
    double fx = (x + .5) * w / tw - .5, fy = (y + .5) * h / th - .5;
    fx = fx < 0 ? 0 : fx > w - 1 ? w - 1 : fx;
    fy = fy < 0 ? 0 : fy > h - 1 ? h - 1 : fy;
    const int x0 = (int)fx, y0 = (int)fy, x1 = x0 + 1 < w ? x0 + 1 : x0, y1 = y0 + 1 < h ? y0 + 1 : y0;
    const double a = fx - x0, b = fy - y0;
    return (s[y0 * stride + x0 * step] * (1 - a) + s[y0 * stride + x1 * step] * a) * (1 - b) +
           (s[y1 * stride + x0 * step] * (1 - a) + s[y1 * stride + x1 * step] * a) * b;
}

static int check_size(int w, int h, int tw, int th, int step, unsigned seed) {
    const int cw = (w + 1) / 2, ch = (h + 1) / 2, tcw = (tw + 1) / 2, tch = (th + 1) / 2, stride = ((w + 31) & ~31) + 32;
    const int c_stride = step == 2 ? stride : stride / 2;
    const size_t y_size = (size_t)(stride * (h - 1) + w), c_size = (size_t)(c_stride * (ch - 1) + cw * step), room = pixels_room(tw, th);
    uint8_t *y = malloc(y_size), *c = malloc(c_size), *c2 = malloc(c_size), *out = malloc(room);
    srand(seed);
    for (size_t i = 0; i < y_size; ++i) y[i] = (uint8_t)rand();
    for (size_t i = 0; i < c_size; ++i) { c[i] = (uint8_t)rand(); c2[i] = (uint8_t)rand(); }
    const struct yuv_picture p = {.y = y, .u = c, .v = step == 2 ? c + 1 : c2, .y_stride = stride, .c_stride = c_stride, .c_step = step,
                                  .width = w, .height = h, .bt709 = true};
    const int middle = th / 3 & ~1;
    (void)pixels_resized(out, tw, th, &p, middle, th);
    const struct yuv_picture q = pixels_resized(out, tw, th, &p, 0, middle);
    int bad = q.width != tw || q.height != th || !q.bt709 || q.full_range || q.v + (size_t)tcw * (size_t)tch != out + room;
    double worst = 0;
    for (int r = 0; r < th; ++r)
        for (int x = 0; x < tw; ++x) {
            const double e = fabs(q.y[r * q.y_stride + x] - sample(y, stride, 1, w, h, x, r, tw, th));
            if (e > worst) worst = e;
        }
    for (int r = 0; r < tch; ++r)
        for (int x = 0; x < tcw; ++x) {
            const double e = fabs(q.u[r * q.c_stride + x] - sample(p.u, c_stride, step, cw, ch, x, r, tcw, tch));
            const double f = fabs(q.v[r * q.c_stride + x] - sample(p.v, c_stride, step, cw, ch, x, r, tcw, tch));
            if (e > worst) worst = e;
            if (f > worst) worst = f;
        }
    bad |= worst > 4.6;                 /* a 128th of a sample each way, between the farthest colours */
    if (bad) printf("BAD %dx%d to %dx%d step %d: %f\n", w, h, tw, th, step, worst);
    free(y); free(c); free(c2); free(out);
    return bad;
}

int main(void) {
    static const int sizes[][2] = {{1280, 524}, {1280, 1}, {16, 16}, {2, 2}, {1, 1}, {17, 3}, {30, 6}, {32, 5}, {33, 7},
                                   {34, 2}, {47, 9}, {48, 4}, {62, 11}, {1278, 13}, {800, 480}, {1280, 496}, {1024, 396}, {1088, 504}};
    int bad = 0, runs = 0;
    for (unsigned i = 0; i < sizeof(sizes) / sizeof(*sizes); ++i)
        for (int k = 0; k < 16; ++k, ++runs)
            bad += check(sizes[i][0], sizes[i][1], k & 1 ? 2 : 1, k & 2, k & 4, k & 8, i * 16u + (unsigned)k);
    static const int resized[][4] = {{1280, 524, 1024, 420}, {1280, 524, 1280, 496}, {800, 480, 1024, 420}, {1280, 524, 1280, 524},
                                     {1280, 496, 1024, 396}, {1280, 524, 1024, 396},
                                     {2, 2, 64, 32}, {1, 1, 5, 5}, {17, 3, 9, 7}, {1920, 1088, 1024, 420}, {33, 7, 1920, 9}};
    for (unsigned i = 0; i < sizeof(resized) / sizeof(*resized); ++i)
        for (int k = 1; k <= 2; ++k, ++runs) bad += check_size(resized[i][0], resized[i][1], resized[i][2], resized[i][3], k, i);
    printf("%d of %d right\n%s\n", runs - bad, runs, bad ? "FAIL" : "OK");
    return bad != 0;
}
