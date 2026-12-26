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

void pixels_bgra(uint8_t *out, int out_stride, const struct yuv_picture *p, int from, int to) {
    const struct factors *f = &factors[p->bt709][p->full_range];
    const int last_sample = (p->width + 1) / 2 - 1;
    for (int row = from; row < to; row += 2) {
        const uint8_t *y0 = p->y + (intptr_t)row * p->y_stride, *y1 = row + 1 < to ? y0 + p->y_stride : y0;
        const uint8_t *u = p->u + (intptr_t)(row / 2) * p->c_stride, *v = p->v + (intptr_t)(row / 2) * p->c_stride;
        uint8_t *out0 = out + (intptr_t)row * out_stride, spare[64];
        uint8_t *out1 = row + 1 < to ? out0 + out_stride : NULL;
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

/* ---- another size ---- */

/* Where sample n of `to` lies among `from`: between `at` and `next`, `part` 128ths of the way. */
struct spot { uint16_t at, next; uint8_t part; };

static struct spot spot(int n, int to, int from) {
    int where = (int)(((int64_t)(2 * n + 1) * from * 64) / to) - 64;
    if (where < 0) where = 0;
    const int at = where >> 7 < from ? where >> 7 : from - 1;
    return (struct spot){(uint16_t)at, (uint16_t)(at + 1 < from ? at + 1 : at), (uint8_t)(where & 127)};
}

static void mix_rows(uint16_t *out, const uint8_t *above, const uint8_t *below, unsigned part, int n) {
    const uint8x8_t b = vdup_n_u8((uint8_t)part), a = vdup_n_u8((uint8_t)(128 - part));
    int i = 0;
    for (; i + 16 <= n; i += 16) {
        const uint8x16_t from = vld1q_u8(above + i), to = vld1q_u8(below + i);
        vst1q_u16(out + i, vmlal_u8(vmull_u8(vget_low_u8(from), a), vget_low_u8(to), b));
        vst1q_u16(out + i + 8, vmlal_u8(vmull_u8(vget_high_u8(from), a), vget_high_u8(to), b));
    }
    for (; i < n; ++i) out[i] = (uint16_t)(above[i] * (128 - part) + below[i] * part);
}

/* Eight samples of the output, whose sources lie within sixteen of the row. */
struct eight { uint16_t from; uint8_t at[16], next[16]; uint16_t part[8]; };

/* False: they lie further apart, or sixteen from there go past the room for a row. */
static bool eight_of(struct eight *e, const struct spot *s, int room) {
    e->from = s[0].at;
    if (e->from + 16 > room) return false;
    for (int i = 0; i < 8; ++i) {
        const int at = s[i].at - e->from, next = s[i].next - e->from;
        if (at < 0 || at > 15 || next < 0 || next > 15) return false;
        e->at[2 * i] = (uint8_t)(2 * at), e->at[2 * i + 1] = (uint8_t)(2 * at + 1);
        e->next[2 * i] = (uint8_t)(2 * next), e->next[2 * i + 1] = (uint8_t)(2 * next + 1);
        e->part[i] = s[i].part;
    }
    return true;
}

static inline uint8x8_t mix_eight(const uint16_t *row, const struct eight *e) {
    const uint8x16x2_t from = {{vreinterpretq_u8_u16(vld1q_u16(row + e->from)), vreinterpretq_u8_u16(vld1q_u16(row + e->from + 8))}};
    const uint16x8_t at = vreinterpretq_u16_u8(vqtbl2q_u8(from, vld1q_u8(e->at)));
    const uint16x8_t next = vreinterpretq_u16_u8(vqtbl2q_u8(from, vld1q_u8(e->next)));
    const uint16x8_t b = vld1q_u16(e->part), a = vsubq_u16(vdupq_n_u16(128), b);
    const uint32x4_t low = vmlal_u16(vmull_u16(vget_low_u16(at), vget_low_u16(a)), vget_low_u16(next), vget_low_u16(b));
    const uint32x4_t high = vmlal_high_u16(vmull_high_u16(at, a), next, b);
    return vmovn_u16(vrshrn_high_n_u32(vrshrn_n_u32(low, 14), high, 14));
}

struct plane { const uint8_t *samples; int stride, step, width, height; };

static void resize(uint8_t *out, int width, int height, const struct plane *p, int first, int end) {
    struct spot across[PIXELS_WIDEST];
    struct eight group[PIXELS_WIDEST / 8];
    uint16_t row[2 * PIXELS_WIDEST];
    int groups = 0;
    for (int x = 0; x < width; ++x) {
        across[x] = spot(x, width, p->width);
        across[x].at = (uint16_t)(across[x].at * p->step);
        across[x].next = (uint16_t)(across[x].next * p->step);
    }
    while (8 * groups + 8 <= width && eight_of(&group[groups], across + 8 * groups, 2 * PIXELS_WIDEST)) ++groups;
    out += (intptr_t)first * width;
    for (int y = first; y < end; ++y, out += width) {
        const struct spot down = spot(y, height, p->height);
        mix_rows(row, p->samples + (intptr_t)down.at * p->stride, p->samples + (intptr_t)down.next * p->stride, down.part,
                 (p->width - 1) * p->step + 1);
        for (int g = 0; g < groups; ++g) vst1_u8(out + 8 * g, mix_eight(row, &group[g]));
        for (int x = 8 * groups; x < width; ++x)
            out[x] = (uint8_t)((row[across[x].at] * (128u - across[x].part) + row[across[x].next] * across[x].part + (1u << 13)) >> 14);
    }
}

size_t pixels_room(int width, int height) {
    return (size_t)width * (size_t)height + 2 * (size_t)((width + 1) / 2) * (size_t)((height + 1) / 2);
}

struct yuv_picture pixels_resized(uint8_t *room, int width, int height, const struct yuv_picture *p, int from, int to) {
    const int cw = (width + 1) / 2, ch = (height + 1) / 2, from_cw = (p->width + 1) / 2, from_ch = (p->height + 1) / 2;
    uint8_t *const u = room + (size_t)width * (size_t)height, *const v = u + (size_t)cw * (size_t)ch;
    resize(room, width, height, &(struct plane){p->y, p->y_stride, 1, p->width, p->height}, from, to);
    resize(u, cw, ch, &(struct plane){p->u, p->c_stride, p->c_step, from_cw, from_ch}, from / 2, (to + 1) / 2);
    resize(v, cw, ch, &(struct plane){p->v, p->c_stride, p->c_step, from_cw, from_ch}, from / 2, (to + 1) / 2);
    return (struct yuv_picture){.y = room, .u = u, .v = v, .y_stride = width, .c_stride = cw, .c_step = 1, .width = width,
                                .height = height, .bt709 = p->bt709, .full_range = p->full_range};
}
