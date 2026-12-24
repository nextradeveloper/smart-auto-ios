/* SPDX-License-Identifier: AGPL-3.0-or-later */
#include "pixels368.h"
#include <arm_neon.h>
#include <string.h>

/* The usual equations with six fraction bits. A luma sample less its black goes in 7 bits up and
 * a chroma sample less 128 goes in 8 bits up, so that the rounding doubling multiply gives six:
 * the factors are 64 * 256 and 64 * 128 times the ones in the standards. */
struct factors { int16_t black, y, rv, gu, gv, bu; };
static const struct factors factors[2][2] = {   /* [bt709][full range] */
    {{16, 19077, 13075, -3209, -6660, 16525}, {0, 16384, 11485, -2819, -5850, 14516}},
    {{16, 19077, 14686, -1747, -4366, 17305}, {0, 16384, 12901, -1535, -3835, 15201}},
};

struct chroma { int16x8_t r, g, b; };

static inline struct chroma chroma(uint8x8_t u, uint8x8_t v, const struct factors *f) {
    const uint8x8_t middle = vdup_n_u8(128);
    const int16x8_t du = vreinterpretq_s16_u16(vshll_n_u8(veor_u8(u, middle), 8));
    const int16x8_t dv = vreinterpretq_s16_u16(vshll_n_u8(veor_u8(v, middle), 8));
    return (struct chroma){vqrdmulhq_n_s16(dv, f->rv),
                           vaddq_s16(vqrdmulhq_n_s16(du, f->gu), vqrdmulhq_n_s16(dv, f->gv)),
                           vqrdmulhq_n_s16(du, f->bu)};
}

static inline int16x8_t luma(uint8x8_t y, const struct factors *f) {
    const int16x8_t d = vsubq_s16(vreinterpretq_s16_u16(vmovl_u8(y)), vdupq_n_s16(f->black));
    return vqrdmulhq_n_s16(vshlq_n_s16(d, 7), f->y);
}

static inline uint8x16_t channel(int16x8_t low, int16x8_t high, int16x8_t c0, int16x8_t c1) {
    return vcombine_u8(vqrshrun_n_s16(vqaddq_s16(low, c0), 6), vqrshrun_n_s16(vqaddq_s16(high, c1), 6));
}

static inline void sixteen(uint8_t *out, uint8x16_t y, const struct chroma *c0, const struct chroma *c1,
                           const struct factors *f) {
    const int16x8_t low = luma(vget_low_u8(y), f), high = luma(vget_high_u8(y), f);
    vst4q_u8(out, ((uint8x16x4_t){{channel(low, high, c0->b, c1->b), channel(low, high, c0->g, c1->g),
                                   channel(low, high, c0->r, c1->r), vdupq_n_u8(255)}}));
}

/* 16 x 2 pixels. u and v hold nine samples: the one after the block is needed too, because every
 * other pixel lies between two samples. */
static inline void block(uint8_t *out0, uint8_t *out1, const uint8_t *y0, const uint8_t *y1, uint8x16_t u,
                         uint8x16_t v, const struct factors *f) {
    const uint8x8_t u0 = vget_low_u8(u), u1 = vget_low_u8(vextq_u8(u, u, 1));
    const uint8x8_t v0 = vget_low_u8(v), v1 = vget_low_u8(vextq_u8(v, v, 1));
    const struct chroma on = chroma(u0, v0, f), between = chroma(vrhadd_u8(u0, u1), vrhadd_u8(v0, v1), f);
    const struct chroma low = {vzip1q_s16(on.r, between.r), vzip1q_s16(on.g, between.g), vzip1q_s16(on.b, between.b)};
    const struct chroma high = {vzip2q_s16(on.r, between.r), vzip2q_s16(on.g, between.g), vzip2q_s16(on.b, between.b)};
    sixteen(out0, vld1q_u8(y0), &low, &high, f);
    sixteen(out1, vld1q_u8(y1), &low, &high, f);
}

void pixels_bgra(uint8_t *out, int out_stride, const struct yuv_picture *p) {
    const struct factors *f = &factors[p->bt709][p->full_range];
    const int last_sample = (p->width + 1) / 2 - 1;
    for (int row = 0; row < p->height; row += 2) {
        const uint8_t *y0 = p->y + (intptr_t)row * p->y_stride, *y1 = row + 1 < p->height ? y0 + p->y_stride : y0;
        const uint8_t *u = p->u + (intptr_t)(row / 2) * p->c_stride, *v = p->v + (intptr_t)(row / 2) * p->c_stride;
        uint8_t *out0 = out + (intptr_t)row * out_stride, spare[64];
        uint8_t *out1 = row + 1 < p->height ? out0 + out_stride : NULL;
        int x = 0;
        /* Whole blocks, as long as the 16 bytes loaded from u and v are all in the row. */
        for (; x / 2 + 15 <= last_sample && x + 16 <= p->width; x += 16) {
            uint8x16_t us, vs;
            if (p->c_step == 2) {
                const bool u_first = u < v;
                const uint8x16x2_t pairs = vld2q_u8((u_first ? u : v) + x);
                us = pairs.val[u_first ? 0 : 1];
                vs = pairs.val[u_first ? 1 : 0];
            } else {
                us = vld1q_u8(u + x / 2);
                vs = vld1q_u8(v + x / 2);
            }
            block(out0 + x * 4, out1 ? out1 + x * 4 : spare, y0 + x, y1 + x, us, vs, f);
        }
        /* The rest by way of small copies; past the edge the last sample goes on. */
        for (; x < p->width; x += 16) {
            uint8_t ys[2][16] = {{0}}, us[16], vs[16], pixels[2][64];
            const int n = p->width - x < 16 ? p->width - x : 16;
            memcpy(ys[0], y0 + x, (size_t)n);
            memcpy(ys[1], y1 + x, (size_t)n);
            for (int i = 0; i < 16; ++i) {
                const int sample = (x / 2 + i < last_sample ? x / 2 + i : last_sample) * p->c_step;
                us[i] = u[sample];
                vs[i] = v[sample];
            }
            block(pixels[0], pixels[1], ys[0], ys[1], vld1q_u8(us), vld1q_u8(vs), f);
            memcpy(out0 + x * 4, pixels[0], (size_t)n * 4);
            if (out1) memcpy(out1 + x * 4, pixels[1], (size_t)n * 4);
        }
    }
}
