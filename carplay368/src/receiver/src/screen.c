/* SPDX-License-Identifier: GPL-3.0-only
 * Wire format adapted from DiPlay ScreenStream.kt and MediaCodecSupport.kt.
 */
#include "c703_screen.h"
#include "c703_trace.h"
#include <sodium.h>
#include <string.h>

static const uint8_t start_code[4] = {0, 0, 0, 1};

static uint32_t le32(const uint8_t *p) {
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 |
           (uint32_t)p[3] << 24;
}

static uint32_t be(const uint8_t *p, unsigned length) {
    uint32_t value = 0;
    for (unsigned i = 0; i < length; ++i) value = (value << 8) | p[i];
    return value;
}

static uint64_t sender_ns(const uint8_t *p) {
    return (uint64_t)le32(p + 12) * 1000000000u +
           ((uint64_t)le32(p + 8) * 1000000000u >> 32);
}

static bool valid_nal(uint8_t h, unsigned type) {
    return !(h & 0x80u) && (h & 31u) == type;
}

static bool copy_sets(const uint8_t *src, size_t size, size_t *pos, unsigned count,
                      unsigned type, uint8_t *out, size_t cap, size_t *used) {
    for (unsigned i = 0; i < count; ++i) {
        if (size - *pos < 2) return false;
        size_t n = be(src + *pos, 2);
        *pos += 2;
        if (!n || n > size - *pos || !valid_nal(src[*pos], type) ||
            cap - *used < 4 || n > cap - *used - 4) return false;
        memcpy(out + *used, start_code, sizeof(start_code));
        memcpy(out + *used + 4, src + *pos, n);
        *used += 4 + n;
        *pos += n;
    }
    return true;
}

/* A picture, or its settings, that make no sense. The stream itself is in order. */
static int pass_over(c703_screen *s, const char *what) {
    if (!s->lost) trace("AIR screen: %s of %zu bytes passed over", what, s->body_size);
    s->lost = true;
    s->configured = false;
    return 0;
}

/* The avcC record, bare or in its box, which may stand in a longer description. */
static int config(c703_screen *s) {
    uint8_t annex[C703_SCREEN_SETTINGS];
    const uint8_t *data = s->body;
    size_t size = s->body_size;
    if (!size) return 0;
    for (size_t i = 4; i + 4 <= size; ++i)
        if (!memcmp(data + i, "avcC", 4)) { data += i + 4; size -= i + 4; break; }
    if (size < 7 || data[0] != 1) return pass_over(s, "settings");
    unsigned length_size = (data[4] & 3u) + 1;
    unsigned sps = data[5] & 31u;
    size_t pos = 6, used = 0;
    if (length_size == 3 || !sps ||
        !copy_sets(data, size, &pos, sps, 7, annex, sizeof(annex), &used) ||
        pos == size) return pass_over(s, "settings");
    unsigned pps = data[pos++];
    if (!pps || !copy_sets(data, size, &pos, pps, 8, annex, sizeof(annex), &used)) return pass_over(s, "settings");
    const bool high = data[1] == 100 || data[1] == 110 || data[1] == 122 || data[1] == 144;
    if (high && size - pos >= 4) {          /* chroma format, bit depths, SPS extensions; then whatever else */
        unsigned ext = data[pos + 3];
        const size_t without = used;
        pos += 4;
        if (!copy_sets(data, size, &pos, ext, 13, annex, sizeof(annex), &used)) used = without;
    }
    if (length_size == s->length_size && used == s->settings_size && !memcmp(annex, s->settings, used)) return 0;
    s->length_size = length_size;
    memcpy(s->settings, annex, used);
    s->settings_size = used;
    s->configured = false;
    return 0;
}

/* 4-byte lengths become start codes in place. 1- or 2-byte lengths use the
 * same buffer: stage the original at the end of the expanded region, then
 * compact forward. Validate the whole access unit before touching it. */
static int frame(c703_screen *s) {
    if (s->body_size < C703_SCREEN_TAG) return 0;   /* nothing sealed in it, so it has no number */
    uint8_t nonce[12] = {0};
    for (unsigned i = 0; i < 8; ++i)
        nonce[i + 4] = (uint8_t)(s->counter >> (8u * i));
    unsigned long long plain_size = 0;
    if (crypto_aead_chacha20poly1305_ietf_decrypt(s->body, &plain_size, NULL, s->body,
            s->body_size, s->header, sizeof(s->header), nonce, s->key) ||
        plain_size != s->body_size - C703_SCREEN_TAG) return C703_SCREEN_AUTH;
    ++s->counter;
    const size_t size = (size_t)plain_size;
    if (!size) return 0;
    if (!s->length_size) return pass_over(s, "a picture without settings");
    const unsigned ls = s->length_size;
    size_t pos = 0, expanded = size;
    bool idr = false;
    while (pos < size) {
        if (size - pos < ls) return pass_over(s, "a picture");
        size_t n = be(s->body + pos, ls);
        pos += ls;
        if (!n || n > size - pos || (s->body[pos] & 0x80u) ||
            !(s->body[pos] & 31u) || s->capacity - expanded < 4u - ls)
            return pass_over(s, "a picture");
        idr |= valid_nal(s->body[pos], 5);
        expanded += 4u - ls;
        pos += n;
    }
    if (!s->configured) {
        if (!idr) {
            s->lost = true;
            return 0;
        }
        if (s->output(s->context, C703_SCREEN_CONFIG, false, 0, s->settings, s->settings_size)) return C703_SCREEN_SINK;
        s->configured = true;
    }
    uint8_t *src = s->body + (expanded - size);
    if (src != s->body) memmove(src, s->body, size);
    size_t dst = 0;
    for (pos = 0; pos < size;) {
        size_t n = be(src + pos, ls);
        pos += ls;
        memcpy(s->body + dst, start_code, sizeof(start_code));
        memmove(s->body + dst + 4, src + pos, n);
        dst += 4 + n;
        pos += n;
    }
    return s->output(s->context, C703_SCREEN_FRAME, idr, sender_ns(s->header),
                      s->body, expanded) ? C703_SCREEN_SINK : 0;
}

int c703_screen_init(c703_screen *s, const uint8_t key[C703_SCREEN_KEY], uint8_t *storage,
                      size_t capacity, c703_screen_output output, void *context) {
    if (!s || !key || !storage || !output || capacity < C703_SCREEN_TAG + 5u ||
        capacity > C703_SCREEN_MAX_BODY || sodium_init() < 0)
        return C703_SCREEN_INVALID;
    *s = (c703_screen){.body = storage, .capacity = capacity, .output = output,
                       .context = context, .live = true};
    memcpy(s->key, key, sizeof(s->key));
    return 0;
}

void c703_screen_close(c703_screen *s) {
    if (!s || !s->live) return;
    sodium_memzero(s->body, s->capacity);
    sodium_memzero(s, sizeof(*s));
}

int c703_screen_end(c703_screen *s) {
    if (!s || !s->live) return C703_SCREEN_INVALID;
    int rc = s->header_used ? C703_SCREEN_INVALID : 0;
    c703_screen_close(s);
    return rc;
}

int c703_screen_feed(c703_screen *s, const uint8_t *p, size_t n) {
    if (!s || !s->live || (!p && n)) return C703_SCREEN_INVALID;
    s->total += n;
    while (n) {
        if (s->header_used < C703_SCREEN_HEADER) {
            size_t take = C703_SCREEN_HEADER - s->header_used;
            if (take > n) take = n;
            memcpy(s->header + s->header_used, p, take);
            s->header_used += take;
            n -= take;
            p += take;
            if (s->header_used != C703_SCREEN_HEADER) continue;
            s->body_size = le32(s->header);
            if (s->body_size > s->capacity) {
                trace("AIR screen: %zu bytes of kind %u", s->body_size, s->header[4]);
                c703_screen_close(s);
                return C703_SCREEN_INVALID;
            }
        }
        size_t take = s->body_size - s->body_used;
        if (take > n) take = n;
        if (take) memcpy(s->body + s->body_used, p, take);
        s->body_used += take;
        n -= take;
        p += take;
        if (s->body_used != s->body_size) continue;
        int rc = 0;
        if (s->header[4] == 0) rc = frame(s);
        else if (s->header[4] == 1) rc = config(s);
        if (rc) {
            c703_screen_close(s);
            return rc;
        }
        s->header_used = 0;
        s->body_used = 0;
    }
    return 0;
}
